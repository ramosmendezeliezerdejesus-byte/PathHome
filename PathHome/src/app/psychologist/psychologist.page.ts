import { ChangeDetectorRef, Component, OnDestroy } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { Router } from '@angular/router';
import { IonContent } from '@ionic/angular';
import { ReportExportService, ReportSection } from '../core/reports/report-export.service';
import { ChildInterestCase, FamilyNotification, FamilyPsychReport, PsychologistFamilyCase, SupabaseService } from '../core/supabase/supabase.service';
import { AppointmentSchedulerComponent, AppointmentSchedulerDraft, AppointmentSchedulerFamilyOption } from '../shared/appointment-scheduler/appointment-scheduler.component';

type PsychologistSection = 'inicio' | 'expedientes' | 'citas' | 'informes' | 'reportes' | 'notificaciones' | 'perfil' | 'casos';

interface CalendarDay { key: string; day: number; inMonth: boolean; }

interface NotificationItem {
  id: string; category: string; title: string; description: string; when: string;
  icon: string; tone: string; read: boolean; relatedFamilyId: string | null;
}

@Component({
  selector: 'app-psychologist',
  templateUrl: './psychologist.page.html',
  styleUrls: [
    './psychologist.page.scss',
    './psychologist.home.scss',
    './psychologist.home-summary.scss',
    './psychologist.home-responsive.scss',
    './psychologist.home-dashboard.scss',
    './psychologist.home-workspace.scss',
    './psychologist.home-dashboard-responsive.scss',
    './psychologist.appointments.scss',
    './psychologist.appointment-calendar.scss',
    './psychologist.appointment-calendar-responsive.scss',
    './psychologist.profile.scss',
    './psychologist.cases.scss',
    './psychologist.case-table.scss',
    './psychologist.case-detail.scss',
    './psychologist.case-workspace.scss',
    './psychologist.institution-report.scss',
    './psychologist.completed-cases.scss',
    './psychologist.reports.scss',
    './psychologist.notifications.scss',
  ],
  standalone: true,
  imports: [IonContent, FormsModule, AppointmentSchedulerComponent],
})
export class PsychologistPage implements OnDestroy {
  activeSection: PsychologistSection = 'inicio';
  mobileMenuOpen = false;
  notificationsEnabled = true;
  appointmentFeedback = '';
  familyAssignmentFeedback = '';
  familyAssignmentError = '';
  reportFeedback = '';
  reportExportBusy = false;
  reportExportError = '';
  profileFeedback = '';
  profilePhotoUrl = '';
  selectedPsychologistFamily: PsychologistFamilyCase | null = null;
  approvedFamilies: PsychologistFamilyCase[] = [];
  psychologistAppointments: import('../core/supabase/supabase.service').FamilyAppointment[] = [];
  familyPsychReports: FamilyPsychReport[] = [];
  childInterestCases: ChildInterestCase[] = [];
  workflowBusyCaseId: string | null = null;
  workflowNotice = '';
  workflowError = '';
  workflowDecisionReason = '';
  workflowDraft = { date: '', time: '', location: '', note: '', observations: '', strengths: '', concerns: '', recommendation: '' };
  reportAppointmentId: string | null = null;
  editingReportId: string | null = null;
  deletingReportId: string | null = null;
  reportSaving = false;
  readonly familyReportDraft = { observations: '', strengths: '', concerns: '', recommendation: '' };
  editingAppointmentId: string | null = null;
  familyAppointmentDraft = { familyId: '', date: '', time: '', location: '', note: '' };
  calendarMonth = new Date(new Date().getFullYear(), new Date().getMonth(), 1);
  selectedCalendarDate = this.toDateKey(new Date());
  activeNotificationFilter = 'Todas';
  notificationError = '';
  notificationsLoading = false;
  profileSaving = false;
  professionalSaving = false;
  profilePhotoSaving = false;
  profilePhotoPath = '';
  profileFeedbackIsError = false;
  private authSubscription: { unsubscribe: () => void } | null = null;
  private workflowNotificationChannel: { unsubscribe: () => Promise<unknown> } | null = null;
  private workspaceLoadPromise: Promise<void> | null = null;
  private workspaceReloadRequested = false;

  readonly sections: { id: PsychologistSection; label: string }[] = [
    { id: 'inicio', label: 'Inicio' },
    { id: 'expedientes', label: 'Expedientes' },
    { id: 'casos', label: 'Casos de vinculación' },
    { id: 'citas', label: 'Citas' },
    { id: 'informes', label: 'Informes' },
    { id: 'reportes', label: 'Reportes' },
    { id: 'notificaciones', label: 'Notificaciones' },
    { id: 'perfil', label: 'Perfil' },
  ];

  readonly notificationFilters = ['Todas', 'Citas', 'Expedientes', 'Evaluaciones', 'Sistema'];


  readonly recentActivity = [
    { title: 'Evaluación pendiente', detail: 'Exp. 2025-0147 · dato demostrativo', when: 'Demo' },
    { title: 'Evaluación registrada', detail: 'Exp. 2025-0136 · dato demostrativo', when: 'Demo' },
  ];

  notifications: NotificationItem[] = [];

  profile = {
    name: 'Usuario', email: '', phone: '', specialty: 'Psicóloga especializada',
    education: '', credentials: '', institution: '', officeHours: '',
  };

  constructor(
    private readonly router: Router,
    private readonly supabase: SupabaseService,
    private readonly changeDetector: ChangeDetectorRef,
    private readonly reportExport: ReportExportService,
  ) {
    this.authSubscription = this.supabase.client.auth.onAuthStateChange((_event, session) => {
      const user = session?.user ?? null;
      window.setTimeout(() => {
        this.applyUser(user);
        if (user) void this.loadWorkspaceData();
      }, 0);
    }).data.subscription;
    void this.loadWorkspaceData();
  }

  ionViewWillEnter(): void {
    void this.loadWorkspaceData();
  }

  ngOnDestroy(): void {
    this.authSubscription?.unsubscribe();
    if (this.workflowNotificationChannel) void this.workflowNotificationChannel.unsubscribe();
  }

  private loadWorkspaceData(): Promise<void> {
    if (this.workspaceLoadPromise) {
      this.workspaceReloadRequested = true;
      return this.workspaceLoadPromise;
    }
    this.workspaceLoadPromise = Promise.all([
      this.loadProfile(),
      this.loadApprovedFamilies(),
      this.loadPsychologistAppointments(),
      this.loadPsychologistReports(),
      this.loadChildInterestCases(),
      this.loadNotifications(),
    ]).then(() => undefined).finally(() => {
      this.changeDetector.detectChanges();
      this.workspaceLoadPromise = null;
      if (this.workspaceReloadRequested) {
        this.workspaceReloadRequested = false;
        void this.loadWorkspaceData();
      }
    });
    return this.workspaceLoadPromise;
  }

  private async loadApprovedFamilies(): Promise<void> {
    try {
      this.approvedFamilies = await this.supabase.listApprovedFamilies();
      if (!this.assignedFamilies.some((family) => family.family_id === this.familyAppointmentDraft.familyId)) {
        this.familyAppointmentDraft.familyId = this.assignedFamilies[0]?.family_id ?? '';
      }
    } catch { /* Supabase migration may not be installed yet. */ }
    finally { this.changeDetector.detectChanges(); }
  }

  private familyHasFinalizedChildCase(familyId: string): boolean {
    return this.completedChildInterestCases.some((item) => item.family_id === familyId);
  }

  private familyHasStartedWork(familyId: string): boolean {
    if (this.familyHasFinalizedChildCase(familyId)) return false;
    if (this.childInterestCases.some((item) => item.family_id === familyId && item.status !== 'finalizado')) return true;
    const reports = this.familyPsychReports.filter((item) => item.family_id === familyId);
    if (reports.some((report) => report.status === 'pendiente' || report.status === 'rechazada')) return true;
    const today = this.toDateKey(new Date());
    return this.psychologistAppointments.some((appointment) => {
      if (appointment.family_id !== familyId || appointment.child_interest_case_id) return false;
      if (!appointment.attended_at) return appointment.appointment_date >= today;
      return !reports.some((report) => report.appointment_id === appointment.id);
    });
  }

  get assignedFamilies(): PsychologistFamilyCase[] {
    return this.approvedFamilies.filter((family) => family.assigned_to_me && !this.familyHasFinalizedChildCase(family.family_id));
  }
  get availableFamilyCases(): PsychologistFamilyCase[] { return this.approvedFamilies.filter((family) => family.available_for_claim); }
  get completedFamilyCases(): PsychologistFamilyCase[] { return this.approvedFamilies.filter((family) => family.status === 'finalizado'); }
  get activeOrAvailableFamilies(): PsychologistFamilyCase[] { return this.approvedFamilies.filter((family) => family.status === 'aprobada'); }

  get activePsychologistCaseSummary(): string {
    const childCase = this.childInterestCases.find((item) => item.psychologist_id && item.status !== 'finalizado' && item.family_id);
    if (childCase) return `Tu expediente activo es el de ${childCase.family_name}, por la vinculación de ${childCase.child_name}.`;
    const assignedFamily = this.assignedFamilies.find((family) => this.familyHasStartedWork(family.family_id));
    if (assignedFamily) return `Tu expediente activo es el de la familia ${assignedFamily.full_name}.`;
    const appointment = this.psychologistAppointments.find((item) => this.familyHasStartedWork(item.family_id) && !item.child_interest_case_id);
    if (appointment) return `Tu expediente activo es el de la familia ${appointment.family_name ?? 'registrada en esta cita'}.`;
    const report = this.familyPsychReports.find((item) => (item.status === 'pendiente' || item.status === 'rechazada') && !this.familyHasFinalizedChildCase(item.family_id));
    if (report) return `Tu expediente activo es el de la familia ${report.family_name}.`;
    return '';
  }

  private async loadPsychologistAppointments(): Promise<void> {
    try { this.psychologistAppointments = await this.supabase.listPsychologistFamilyAppointments(); }
    catch { /* La migración de citas debe estar aplicada. */ }
    finally { this.changeDetector.detectChanges(); }
  }

  private async loadPsychologistReports(): Promise<void> {
    try { this.familyPsychReports = await this.supabase.listPsychologistReports(); }
    catch { /* La migración de informes puede no estar instalada aún. */ }
    finally { this.changeDetector.detectChanges(); }
  }

  async loadChildInterestCases(): Promise<void> {
    try {
      const [cases, appointments] = await Promise.all([
        this.supabase.listChildInterestCases(),
        this.supabase.listPsychologistFamilyAppointments().catch(() => []),
      ]);
      this.childInterestCases = await Promise.all(cases.map(async (item) => {
        if (!item.psychologist_id) return item;
        if (item.status === 'cita_hogar_programada') {
          const appointment = appointments.find((candidate) => candidate.child_interest_case_id === item.id && candidate.appointment_type === 'visita_hogar');
          return { ...item, family_home_address: appointment?.appointment_location ?? null };
        }
        if (item.status !== 'visita_hogar_disponible') return item;
        try {
          const familyHomeAddress = await this.supabase.getFamilyHomeAddressForPsychologist(item.id);
          return { ...item, family_home_address: familyHomeAddress };
        } catch { return { ...item, family_home_address: null }; }
      }));
    }
    catch { this.childInterestCases = []; }
    finally { this.changeDetector.detectChanges(); }
  }

  get psychologistHasActiveInterestCase(): boolean {
    return this.childInterestCases.some((item) => item.psychologist_id && item.status !== 'finalizado' && item.family_id !== null)
      || this.assignedFamilies.some((family) => this.familyHasStartedWork(family.family_id))
      || this.psychologistAppointments.some((item) => this.familyHasStartedWork(item.family_id))
      || this.familyPsychReports.some((item) => this.familyHasStartedWork(item.family_id));
  }
  get activeChildInterestCases(): ChildInterestCase[] { return this.childInterestCases.filter((item) => item.status !== 'finalizado'); }
  get completedChildInterestCases(): ChildInterestCase[] { return this.childInterestCases.filter((item) => item.status === 'finalizado'); }
  isOtherPsychologistCase(item: ChildInterestCase): boolean { return !!item.psychologist_id && item.family_id === null; }

  async downloadOperationalReport(format: 'pdf' | 'excel'): Promise<void> {
    this.reportExportBusy = true; this.reportExportError = ''; this.changeDetector.detectChanges();
    try {
      const sections: ReportSection[] = [
        { name: 'Solicitudes', rows: this.approvedFamilies.map((family) => ({ Familia: family.full_name, Correo: family.email, Estado: family.status, Asignación: family.assigned_to_me ? 'A mi cargo' : family.available_for_claim ? 'Disponible' : 'No asignado' })) },
        { name: 'Documentos', rows: this.assignedFamilies.flatMap((family) => family.documents.map((document) => ({ Familia: family.full_name, Documento: document.document_type, Archivo: document.name, Fecha: document.created_at }))) },
        { name: 'Citas', rows: this.psychologistAppointments.map((appointment) => ({ Familia: appointment.family_name ?? 'Familia', Cita: appointment.title, Fecha: appointment.appointment_date, Hora: appointment.appointment_time.slice(0, 5), Estado: appointment.attended_at ? 'Realizada' : 'Pendiente' })) },
        { name: 'Procesos', rows: this.childInterestCases.map((item) => ({ Familia: item.family_name, Niño: item.child_name, Proceso: 'Vinculación familiar', Estado: item.status, Decisión: item.institution_decision ?? 'Pendiente', Fecha: item.created_at })) },
        { name: 'Informes', rows: this.familyPsychReports.map((report) => ({ Familia: report.family_name, Fecha: report.appointment_date, Estado: report.status, 'Observaciones profesionales': report.observations, Recomendación: report.recommendation })) },
        { name: 'Niños de tus procesos', rows: [...new Map(this.childInterestCases.map((item) => [item.child_id ?? item.id, item])).values()].map((item) => ({ Niño: item.child_name, Edad: item.child_age ?? 'No indicada', Familia: item.family_name, Proceso: 'Vinculación familiar', Estado: item.status, Decisión: item.institution_decision ?? 'Pendiente', 'Fecha de registro': item.created_at })) },
        { name: 'Niños entregados a familias', rows: this.childInterestCases.filter((item) => ['entrega_confirmada', 'finalizado'].includes(item.status) && !!item.attended_at).map((item) => ({ Niño: item.child_name, Edad: item.child_age ?? 'No indicada', Familia: item.family_name, Estado: 'Entregado', 'Fecha de entrega': item.attended_at ?? '—', 'Proceso finalizado': item.status === 'finalizado' ? 'Sí' : 'No' })) },
      ];
      if (format === 'pdf') await this.reportExport.exportPdf('Reporte psicológico', 'Expedientes asignados, citas, procesos e informes de tu cuenta', sections);
      else await this.reportExport.exportExcel('Reporte psicológico', 'Expedientes asignados, citas, documentos, procesos e informes de tu cuenta', sections);
    } catch (error) { this.reportExportError = error instanceof Error ? error.message : 'No se pudo generar el reporte.'; }
    finally { this.reportExportBusy = false; this.changeDetector.detectChanges(); }
  }

  async claimApprovedFamilyCase(family: PsychologistFamilyCase): Promise<void> {
    this.familyAssignmentError = '';
    this.familyAssignmentFeedback = '';
    if (!family.available_for_claim || this.psychologistHasActiveInterestCase) {
      this.familyAssignmentError = this.psychologistHasActiveInterestCase
        ? `${this.activePsychologistCaseSummary} No puedes tomar otro expediente todavía.`
        : 'Este expediente ya fue tomado por otro psicólogo.';
      return;
    }
    this.workflowBusyCaseId = family.family_id;
    try {
      await this.supabase.claimApprovedFamilyCase(family.family_id);
      this.familyAssignmentFeedback = `Tomaste el expediente de ${family.full_name}. Ya puedes revisar sus documentos y continuar su evaluación.`;
      await this.loadApprovedFamilies();
      this.selectedPsychologistFamily = this.approvedFamilies.find((item) => item.family_id === family.family_id) ?? null;
    } catch (error) {
      this.familyAssignmentError = error instanceof Error ? error.message : 'No se pudo tomar el expediente.';
      await this.loadApprovedFamilies();
      this.selectedPsychologistFamily = this.approvedFamilies.find((item) => item.family_id === family.family_id) ?? null;
    } finally {
      this.workflowBusyCaseId = null;
      this.changeDetector.detectChanges();
    }
  }

  async claimInterestCase(item: ChildInterestCase): Promise<void> {
    this.workflowBusyCaseId = item.id; this.workflowError = ''; this.workflowNotice = '';
    try { await this.supabase.claimChildInterestCase(item.id); this.workflowNotice = 'El caso quedó asignado exclusivamente a ti.'; await this.loadChildInterestCases(); }
    catch (error) { this.workflowError = error instanceof Error ? error.message : 'No se pudo tomar el caso.'; }
    finally { this.workflowBusyCaseId = null; this.changeDetector.detectChanges(); }
  }

  async scheduleWorkflowAppointment(item: ChildInterestCase, draft?: AppointmentSchedulerDraft): Promise<void> {
    const date = draft?.date ?? this.workflowDraft.date;
    const time = draft?.time ?? this.workflowDraft.time;
    const location = item.family_home_address?.trim() ?? '';
    const note = draft?.note ?? this.workflowDraft.note;
    if (!date || !time) { this.workflowError = 'Selecciona fecha y hora.'; return; }
    if (!location) { this.workflowError = 'La familia debe registrar la dirección de su hogar antes de agendar la visita.'; return; }
    this.workflowBusyCaseId = item.id; this.workflowError = '';
    try {
      await this.supabase.scheduleChildCaseAppointment({ caseId: item.id, type: 'visita_hogar', date, time, location, note });
      this.workflowNotice = 'Visita al hogar agendada. La familia y la institución recibieron el aviso.';
      this.workflowDraft = { ...this.workflowDraft, date: '', time: '', location: '', note: '' };
      this.workflowBusyCaseId = null;
      this.changeDetector.detectChanges();
      void this.loadChildInterestCases();
    }
    catch (error) { this.workflowError = error instanceof Error ? error.message : 'No se pudo agendar la visita.'; }
    finally { this.workflowBusyCaseId = null; this.changeDetector.detectChanges(); }
  }

  googleMapsDirections(location: string | null | undefined): string {
    return `https://www.google.com/maps/dir/?api=1&destination=${encodeURIComponent(location?.trim() ?? '')}`;
  }

  async confirmWorkflowAppointment(item: ChildInterestCase): Promise<void> {
    if (!item.appointment_id || !item.appointment_date || item.appointment_date > new Date().toISOString().slice(0,10)) { this.workflowError = 'La asistencia se confirma el día de la cita o después.'; return; }
    this.workflowBusyCaseId = item.id;
    try { await this.supabase.confirmChildCaseAppointment(item.appointment_id); this.workflowNotice = item.status === 'cita_entrega_programada' ? 'Entrega confirmada. Cierra el caso para marcarlo como finalizado.' : 'Visita confirmada. Completa la evaluación del hogar.'; await this.loadChildInterestCases(); }
    catch (error) { this.workflowError = this.readWorkflowError(error, 'No se pudo confirmar la cita.'); }
    finally { this.workflowBusyCaseId = null; this.changeDetector.detectChanges(); }
  }

  async submitWorkflowEvaluation(item: ChildInterestCase): Promise<void> {
    const d = this.workflowDraft;
    if (!d.observations.trim() || !d.recommendation.trim()) { this.workflowError = 'Completa observaciones y recomendación.'; return; }
    this.workflowError = '';
    this.workflowNotice = '';
    this.workflowBusyCaseId = item.id;
    try {
      await this.supabase.submitChildCaseReport({ caseId: item.id, observations: d.observations.trim(), strengths: d.strengths.trim(), concerns: d.concerns.trim(), recommendation: d.recommendation.trim() });
      this.workflowNotice = 'Evaluación enviada a la institución responsable.';
      this.workflowDraft = { ...d, observations: '', strengths: '', concerns: '', recommendation: '' };
      this.workflowBusyCaseId = null;
      this.changeDetector.detectChanges();
      void this.loadChildInterestCases();
    }
    catch (error) { this.workflowError = this.readWorkflowError(error, 'No se pudo enviar la evaluación.'); }
    finally { this.workflowBusyCaseId = null; this.changeDetector.detectChanges(); }
  }

  private readWorkflowError(error: unknown, fallback: string): string {
    if (error instanceof Error && error.message.trim()) return error.message;
    if (error && typeof error === 'object' && 'message' in error && typeof error.message === 'string' && error.message.trim()) return error.message;
    return fallback;
  }

  async reviewInstitutionReport(item: ChildInterestCase, approve: boolean): Promise<void> {
    if (!item.report_id) return;
    this.workflowBusyCaseId = item.id;
    try { await this.supabase.decideInstitutionVisitReport(item.report_id, approve, this.workflowDecisionReason); this.workflowNotice = approve ? 'Informe aprobado. Ya puedes programar la visita al hogar.' : 'Informe devuelto a la institución para corregirlo.'; this.workflowDecisionReason = ''; await this.loadChildInterestCases(); }
    catch (error) { this.workflowError = error instanceof Error ? error.message : 'No se pudo registrar la revisión.'; }
    finally { this.workflowBusyCaseId = null; this.changeDetector.detectChanges(); }
  }

  async closeInterestCase(item: ChildInterestCase): Promise<void> {
    this.workflowBusyCaseId = item.id;
    try { await this.supabase.closeChildInterestCase(item.id); this.workflowNotice = 'Caso cerrado. Tu disponibilidad para tomar otro caso fue restablecida.'; await this.loadChildInterestCases(); }
    catch (error) { this.workflowError = error instanceof Error ? error.message : 'No se pudo cerrar el caso.'; }
    finally { this.workflowBusyCaseId = null; this.changeDetector.detectChanges(); }
  }

  private async loadNotifications(): Promise<void> {
    this.notificationsLoading = true;
    try {
      const rows = await this.supabase.listMyFamilyNotifications();
      await this.subscribeToWorkflowNotifications();
      this.notifications = rows.map((item: FamilyNotification) => ({
        id: item.id,
        category: item.title === 'Familia lista para evaluación' ? 'Expedientes' : item.category === 'cita' ? 'Citas' : item.category === 'documento' ? 'Expedientes' : 'Sistema',
        title: item.title,
        description: item.message,
        when: new Date(item.created_at).toLocaleString('es-DO', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }),
        icon: item.title === 'Familia lista para evaluación' || item.category === 'documento' ? 'folder' : item.category === 'cita' ? 'calendar' : 'bell',
        tone: item.title === 'Familia lista para evaluación' || item.category === 'documento' ? 'lilac-tone' : item.category === 'cita' ? 'blue-tone' : 'pink-tone',
        read: !!item.read_at,
        relatedFamilyId: item.related_family_id ?? null,
      }));
      this.notificationError = '';
    } catch {
      this.notifications = [];
      this.notificationError = 'No se pudieron cargar las notificaciones. Verifica que el módulo esté configurado.';
    } finally {
      this.notificationsLoading = false;
      this.changeDetector.detectChanges();
    }
  }

  private async subscribeToWorkflowNotifications(): Promise<void> {
    if (this.workflowNotificationChannel) return;
    const { data, error } = await this.supabase.client.auth.getSession();
    const psychologistId = data.session?.user.id;
    if (error || !psychologistId) return;
    this.workflowNotificationChannel = this.supabase.client.channel(`psychologist-case-notifications-${psychologistId}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'family_notifications', filter: `family_id=eq.${psychologistId}` }, () => {
        void this.loadNotifications();
        void this.loadApprovedFamilies();
        void this.loadChildInterestCases();
        void this.loadPsychologistAppointments();
      })
      .on('postgres_changes', { event: '*', schema: 'public', table: 'family_cases' }, () => {
        void this.loadApprovedFamilies();
      })
      .subscribe();
  }

  get calendarMonthLabel(): string {
    return this.calendarMonth.toLocaleDateString('es-DO', { month: 'long', year: 'numeric' });
  }

  get selectedCalendarLabel(): string {
    return new Date(`${this.selectedCalendarDate}T12:00:00`).toLocaleDateString('es-DO', {
      weekday: 'long', day: 'numeric', month: 'long', year: 'numeric',
    });
  }

  get calendarWeeks(): CalendarDay[][] {
    const year = this.calendarMonth.getFullYear();
    const month = this.calendarMonth.getMonth();
    const offset = (new Date(year, month, 1).getDay() + 6) % 7;
    const start = new Date(year, month, 1 - offset);
    const days = Array.from({ length: 42 }, (_, index) => {
      const date = new Date(start.getFullYear(), start.getMonth(), start.getDate() + index);
      return { key: this.toDateKey(date), day: date.getDate(), inMonth: date.getMonth() === month };
    });
    return Array.from({ length: 6 }, (_, index) => days.slice(index * 7, index * 7 + 7));
  }

  get selectedDayAppointments(): import('../core/supabase/supabase.service').FamilyAppointment[] {
    return this.psychologistAppointments.filter((appointment) => appointment.appointment_date === this.selectedCalendarDate);
  }

  hasAppointment(date: string): boolean {
    return this.psychologistAppointments.some((appointment) => appointment.appointment_date === date);
  }

  selectCalendarDay(date: string): void {
    this.selectedCalendarDate = date;
    this.familyAppointmentDraft.date = date;
  }

  moveCalendarMonth(amount: number): void {
    this.calendarMonth = new Date(this.calendarMonth.getFullYear(), this.calendarMonth.getMonth() + amount, 1);
  }

  goToToday(): void {
    const today = new Date();
    this.calendarMonth = new Date(today.getFullYear(), today.getMonth(), 1);
    this.selectCalendarDay(this.toDateKey(today));
  }

  formatAppointmentDate(value: string): string {
    return new Date(`${value}T12:00:00`).toLocaleDateString('es-DO', {
      day: 'numeric', month: 'long', year: 'numeric',
    });
  }

  private toDateKey(date: Date): string {
    return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`;
  }

  familyDocumentDate(value: string): string {
    return new Date(value).toLocaleDateString('es-DO', { day: 'numeric', month: 'short', year: 'numeric' });
  }

  openApprovedFamily(family: PsychologistFamilyCase): void {
    this.familyAssignmentFeedback = '';
    this.familyAssignmentError = '';
    this.selectedPsychologistFamily = family;
  }

  closeApprovedFamily(): void {
    this.selectedPsychologistFamily = null;
  }

  scheduleFamilyFromRecord(family: PsychologistFamilyCase): void {
    this.familyAppointmentDraft.familyId = family.family_id;
    this.showSection('citas');
  }

  async scheduleApprovedFamilyAppointment(draft?: AppointmentSchedulerDraft): Promise<void> {
    const familyId = draft?.familyId ?? this.familyAppointmentDraft.familyId;
    const date = draft?.date ?? this.familyAppointmentDraft.date;
    const time = draft?.time ?? this.familyAppointmentDraft.time;
    const location = draft?.location ?? this.familyAppointmentDraft.location;
    const note = draft?.note ?? this.familyAppointmentDraft.note;
    const family = this.assignedFamilies.find((item) => item.family_id === familyId);
    if (!family || !date || !time || !location.trim()) {
      this.appointmentFeedback = 'Elige una familia aprobada y completa la fecha, la hora y la dirección.';
      return;
    }
    try {
      const details = { familyId: family.family_id, date, time, location, note };
      if (this.editingAppointmentId) {
        await this.supabase.updateFamilyAppointment(this.editingAppointmentId, details);
        this.appointmentFeedback = 'Cita actualizada y visible en la cuenta familiar.';
      } else {
        await this.supabase.scheduleFamilyAppointment({ ...details, title: 'Cita psicológica' });
        this.appointmentFeedback = `Cita agendada para ${family.full_name}. Ya está disponible en su cuenta familiar.`;
      }
      const appointmentDate = new Date(`${details.date}T12:00:00`);
      this.calendarMonth = new Date(appointmentDate.getFullYear(), appointmentDate.getMonth(), 1);
      this.selectedCalendarDate = details.date;
      await this.loadPsychologistAppointments();
      this.editingAppointmentId = null;
      this.familyAppointmentDraft.familyId = this.assignedFamilies[0]?.family_id ?? '';
      this.familyAppointmentDraft.date = '';
      this.familyAppointmentDraft.time = '';
      this.familyAppointmentDraft.location = '';
      this.familyAppointmentDraft.note = '';
    } catch (error) { this.appointmentFeedback = error instanceof Error ? error.message : 'No se pudo agendar la cita.'; }
  }

  get approvedFamilyAppointmentOptions(): AppointmentSchedulerFamilyOption[] {
    return this.assignedFamilies.map((family) => ({ id: family.family_id, label: `${family.full_name} · ${family.documents.length} documento(s)` }));
  }

  async confirmFamilyArrival(appointment: import('../core/supabase/supabase.service').FamilyAppointment): Promise<void> {
    try {
      await this.supabase.markFamilyAppointmentAttended(appointment.id);
      await this.loadPsychologistAppointments();
      this.reportAppointmentId = appointment.id;
      this.familyReportDraft.observations = '';
      this.familyReportDraft.strengths = '';
      this.familyReportDraft.concerns = '';
      this.familyReportDraft.recommendation = '';
      this.showSection('informes');
      this.reportFeedback = `Asistencia de ${appointment.family_name ?? 'la familia'} confirmada. Completa el informe para enviarlo a la institución.`;
    } catch (error) {
      this.appointmentFeedback = this.readWorkflowError(error, 'No se pudo confirmar la asistencia.');
    } finally { this.changeDetector.detectChanges(); }
  }

  get reportAppointment(): import('../core/supabase/supabase.service').FamilyAppointment | null {
    const appointment = this.psychologistAppointments.find((item) => item.id === this.reportAppointmentId);
    if (appointment) return appointment;
    const report = this.familyPsychReports.find((item) => item.appointment_id === this.reportAppointmentId);
    return report ? {
      id: report.appointment_id,
      family_id: report.family_id,
      psychologist_id: report.psychologist_id,
      title: 'Evaluación psicológica',
      appointment_date: report.appointment_date,
      appointment_time: report.appointment_time,
      appointment_location: null,
      note: null,
      created_at: report.created_at,
      family_name: report.family_name,
      attended_at: null,
    } : null;
  }

  hasReportForAppointment(appointmentId: string): boolean {
    return this.familyPsychReports.some((report) => report.appointment_id === appointmentId);
  }

  async submitFamilyPsychReport(): Promise<void> {
    if (!this.reportAppointmentId) return;
    this.reportSaving = true;
    this.reportFeedback = '';
    try {
      if (this.editingReportId) {
        await this.supabase.updatePsychologistFamilyReport(this.editingReportId, this.familyReportDraft);
        this.reportFeedback = 'Informe actualizado y enviado nuevamente a la institución para su revisión.';
      } else {
        await this.supabase.saveFamilyPsychReport({ appointmentId: this.reportAppointmentId, ...this.familyReportDraft });
        this.reportFeedback = 'Informe enviado a las instituciones para su decisión.';
      }
      this.reportAppointmentId = null;
      this.editingReportId = null;
      this.familyReportDraft.observations = '';
      this.familyReportDraft.strengths = '';
      this.familyReportDraft.concerns = '';
      this.familyReportDraft.recommendation = '';
      await this.loadPsychologistReports();
      await this.loadPsychologistAppointments();
    } catch (error) { this.reportFeedback = error instanceof Error ? error.message : 'No se pudo enviar el informe.'; }
    finally { this.reportSaving = false; this.changeDetector.detectChanges(); }
  }

  editFamilyPsychReport(report: FamilyPsychReport): void {
    if (report.status !== 'pendiente') {
      this.reportFeedback = 'Este informe ya fue revisado por la institución y no se puede editar.';
      this.changeDetector.detectChanges();
      return;
    }
    this.editingReportId = report.id;
    this.reportAppointmentId = report.appointment_id;
    this.familyReportDraft.observations = report.observations;
    this.familyReportDraft.strengths = report.strengths;
    this.familyReportDraft.concerns = report.concerns;
    this.familyReportDraft.recommendation = report.recommendation;
    this.reportFeedback = 'Editando este informe. Al guardar, la institución tendrá que revisar la versión actualizada.';
    this.activeSection = 'informes';
    this.mobileMenuOpen = false;
  }

  cancelReportEdit(): void {
    this.editingReportId = null;
    this.reportAppointmentId = null;
    this.familyReportDraft.observations = '';
    this.familyReportDraft.strengths = '';
    this.familyReportDraft.concerns = '';
    this.familyReportDraft.recommendation = '';
    this.reportFeedback = '';
  }

  async deleteFamilyPsychReport(report: FamilyPsychReport): Promise<void> {
    const confirmed = window.confirm(`¿Eliminar el informe de ${report.family_name}? La institución ya no podrá revisarlo.`);
    if (!confirmed) return;
    this.deletingReportId = report.id;
    this.reportFeedback = '';
    try {
      await this.supabase.deletePsychologistFamilyReport(report.id);
      if (this.editingReportId === report.id) this.cancelReportEdit();
      this.reportFeedback = 'Informe eliminado. El resultado de la familia queda pendiente hasta que envíes otro informe.';
      await this.loadPsychologistReports();
    } catch (error) { this.reportFeedback = error instanceof Error ? error.message : 'No se pudo eliminar el informe.'; }
    finally { this.deletingReportId = null; this.changeDetector.detectChanges(); }
  }

  editFamilyAppointment(appointment: import('../core/supabase/supabase.service').FamilyAppointment): void {
    this.editingAppointmentId = appointment.id;
    this.familyAppointmentDraft = {
      familyId: appointment.family_id,
      date: appointment.appointment_date,
      time: appointment.appointment_time.slice(0, 5),
      location: appointment.appointment_location ?? '',
      note: appointment.note ?? '',
    };
    this.appointmentFeedback = '';
  }

  async deleteFamilyAppointment(appointmentId: string): Promise<void> {
    try {
      await this.supabase.deleteFamilyAppointment(appointmentId);
      this.psychologistAppointments = this.psychologistAppointments.filter((appointment) => appointment.id !== appointmentId);
      if (this.editingAppointmentId === appointmentId) this.editingAppointmentId = null;
      this.appointmentFeedback = 'Cita eliminada.';
    } catch (error) { this.appointmentFeedback = error instanceof Error ? error.message : 'No se pudo eliminar la cita.'; }
  }

  async openFamilyDocument(path: string): Promise<void> {
    try {
      const url = await this.supabase.getFamilyDocumentUrl(path);
      window.open(url, '_blank', 'noopener');
    } catch (error) {
      this.appointmentFeedback = error instanceof Error ? error.message : 'No se pudo abrir el documento.';
    }
  }

  applicationFields(answers: Record<string, unknown>): { label: string; value: string }[] {
    const labels: Record<string, string> = { firstName: 'Nombre(s)', lastName: 'Apellidos', email: 'Correo electrónico', phone: 'Teléfono', householdType: 'Tipo de hogar', householdSize: 'Personas en el hogar', householdNotes: 'Información del hogar', motivation: 'Motivación para adoptar', availability: 'Disponibilidad', supportNetwork: 'Red de apoyo', preparationNotes: 'Preparación y disponibilidad' };
    return Object.entries(labels).map(([key, label]) => ({ label, value: Array.isArray(answers[key]) ? (answers[key] as unknown[]).join(', ') || 'No indicado' : String(answers[key] ?? '').trim() || 'No indicado' }));
  }

  openFamilyApplication(answers: Record<string, unknown>): void {
    const fields = this.applicationFields(answers);
    const rows = fields.map(({ label, value }) => `<tr><th>${label}</th><td>${value}</td></tr>`).join('');
    const escaped = rows.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/&lt;(tr|\/tr|th|\/th|td|\/td)&gt;/g, '<$1>');
    const document = new Blob([`<!doctype html><html lang="es"><meta charset="utf-8"><title>Formulario de solicitud</title><style>body{font:16px Arial,sans-serif;color:#454d7b;margin:40px}h1{font-size:24px}table{border-collapse:collapse;width:100%}th,td{text-align:left;padding:12px;border-bottom:1px solid #e7e2ef;vertical-align:top}th{width:30%}</style><h1>Formulario de solicitud familiar</h1><table>${escaped}</table></html>`], { type: 'text/html' });
    window.open(URL.createObjectURL(document), '_blank', 'noopener');
  }

  private async loadProfile(): Promise<void> {
    try {
      const { data, error } = await this.supabase.client.auth.getUser();
      if (error) throw error;
      const user = data.user;
      this.applyUser(user);
      if (!user) return;
      const { data: profile, error: profileError } = await this.supabase.client.from('profiles')
        .select('avatar_path').eq('id', user.id).maybeSingle();
      if (profileError) throw profileError;
      this.profilePhotoPath = typeof profile?.avatar_path === 'string' ? profile.avatar_path : '';
      this.profilePhotoUrl = this.profilePhotoPath ? await this.supabase.getMyProfilePhotoUrl(this.profilePhotoPath) : '';
    } catch { /* El listener de sesión volverá a cargar el perfil cuando esté disponible. */ }
    finally { this.changeDetector.detectChanges(); }
  }

  private applyUser(user: { email?: string; user_metadata?: Record<string, unknown> } | null): void {
    if (!user) return;
    const metadata = user.user_metadata ?? {};
    const name = metadata['full_name'] ?? metadata['name'] ?? metadata['display_name'];
    this.profile.name = typeof name === 'string' && name.trim()
      ? name.trim()
      : user.email?.split('@')[0]?.replace(/[._-]+/g, ' ') ?? 'Usuario';
    this.profile.email = user.email ?? '';
    if (typeof metadata['phone'] === 'string') this.profile.phone = metadata['phone'];
    if (typeof metadata['specialty'] === 'string') this.profile.specialty = metadata['specialty'];
    if (typeof metadata['education'] === 'string') this.profile.education = metadata['education'];
    if (typeof metadata['credentials'] === 'string') this.profile.credentials = metadata['credentials'];
    if (typeof metadata['institution'] === 'string') this.profile.institution = metadata['institution'];
  }

  get filteredNotifications(): NotificationItem[] {
    return this.notifications.filter((item) => this.activeNotificationFilter === 'Todas' || item.category === this.activeNotificationFilter);
  }

  get unreadCount(): number { return this.notifications.filter((item) => !item.read).length; }

  showSection(section: PsychologistSection): void {
    this.activeSection = section;
    this.mobileMenuOpen = false;
    if (section === 'expedientes') void this.loadApprovedFamilies();
    if (section === 'casos') void this.loadChildInterestCases();
    if (section === 'notificaciones') void this.loadNotifications();
    if (section === 'informes') { void this.loadPsychologistReports(); void this.loadPsychologistAppointments(); }
    if (section !== 'expedientes') this.selectedPsychologistFamily = null;
    this.appointmentFeedback = '';
    this.reportFeedback = '';
    this.profileFeedback = '';
  }

  toggleMobileMenu(): void {
    this.mobileMenuOpen = !this.mobileMenuOpen;
  }

  async toggleNotification(id: string): Promise<void> {
    const item = this.notifications.find((notification) => notification.id === id);
    if (!item || item.read) return;
    item.read = true;
    try { await this.supabase.markFamilyNotificationRead(id); }
    catch { item.read = false; this.notificationError = 'No se pudo marcar la notificación como leída.'; }
  }

  async openNotification(notification: NotificationItem): Promise<void> {
    await this.toggleNotification(notification.id);
    if (notification.title === 'Nuevo expediente disponible') {
      await this.loadApprovedFamilies();
      this.showSection('expedientes');
      return;
    }
    const scheduleFromReview = notification.title === 'Familia lista para evaluación'
      || notification.title === 'Familia no aceptada para el catálogo';
    if (!scheduleFromReview || !notification.relatedFamilyId) return;

    if (!this.approvedFamilies.some((family) => family.family_id === notification.relatedFamilyId)) {
      await this.loadApprovedFamilies();
    }
    const family = this.approvedFamilies.find((item) => item.family_id === notification.relatedFamilyId && item.assigned_to_me);
    if (!family) {
      this.notificationError = 'La familia de esta notificación ya no está disponible para agendar.';
      this.changeDetector.detectChanges();
      return;
    }

    this.showSection('citas');
    this.familyAppointmentDraft.familyId = family.family_id;
    if (notification.title === 'Familia no aceptada para el catálogo') {
      this.appointmentFeedback = 'La institución dejó indicaciones para seguimiento. Puedes programar una nueva cita con esta familia.';
    }
    window.setTimeout(() => {
      const form = document.getElementById('appointment-form');
      form?.scrollIntoView({ behavior: 'smooth', block: 'start' });
      form?.querySelector<HTMLSelectElement>('select[name="approvedFamily"]')?.focus({ preventScroll: true });
    }, 0);
  }

  async markAllRead(): Promise<void> {
    this.notifications.forEach((item) => item.read = true);
    try { await this.supabase.markAllMyFamilyNotificationsRead(); }
    catch { await this.loadNotifications(); this.notificationError = 'No se pudieron marcar las notificaciones como leídas.'; }
  }
  async changeProfilePhoto(event: Event): Promise<void> {
    const input = event.target as HTMLInputElement;
    const file = input.files?.[0];
    if (!file) return;
    if (!['image/jpeg', 'image/png', 'image/webp'].includes(file.type)) {
      this.profileFeedback = 'La foto debe ser JPG, PNG o WebP.';
      this.profileFeedbackIsError = true;
      input.value = '';
      return;
    }
    if (file.size > 5 * 1024 * 1024) {
      this.profileFeedback = 'La foto no puede superar los 5 MB.';
      this.profileFeedbackIsError = true;
      input.value = '';
      return;
    }
    this.profilePhotoSaving = true;
    this.profileFeedback = '';
    this.profileFeedbackIsError = false;
    try {
      const photo = await this.supabase.uploadMyProfilePhoto(file);
      this.profilePhotoPath = photo.path;
      this.profilePhotoUrl = photo.signedUrl;
      this.profileFeedback = 'Foto de perfil actualizada y guardada.';
    } catch (error) {
      this.profileFeedback = error instanceof Error ? error.message : 'No se pudo guardar la foto de perfil.';
      this.profileFeedbackIsError = true;
    } finally {
      this.profilePhotoSaving = false;
      input.value = '';
      this.changeDetector.detectChanges();
    }
  }

  async savePersonalProfile(): Promise<void> {
    const fullName = this.profile.name.trim();
    const email = this.profile.email.trim();
    if (!fullName || !email) { this.profileFeedback = 'Completa tu nombre y correo electrónico.'; this.profileFeedbackIsError = true; return; }
    this.profileSaving = true;
    this.profileFeedback = '';
    this.profileFeedbackIsError = false;
    try {
      const { data: auth, error: authError } = await this.supabase.client.auth.getUser();
      if (authError) throw authError;
      if (!auth.user) throw new Error('Inicia sesión nuevamente para guardar el perfil.');
      const emailChanged = auth.user.email?.toLowerCase() !== email.toLowerCase();
      const { data, error } = await this.supabase.client.auth.updateUser({
        ...(emailChanged ? { email } : {}),
        data: { ...auth.user.user_metadata, full_name: fullName, phone: this.profile.phone.trim() },
      });
      if (error) throw error;
      const { error: profileError } = await this.supabase.client.from('profiles')
        .update({ full_name: fullName, phone: this.profile.phone.trim() }).eq('id', auth.user.id);
      if (profileError) throw profileError;
      this.applyUser(data.user ?? auth.user);
      this.profileFeedback = emailChanged
        ? 'Información guardada. Revisa tu correo para confirmar el cambio de dirección.'
        : 'Información personal guardada.';
    } catch (error) {
      this.profileFeedback = error instanceof Error ? error.message : 'No se pudo guardar la información personal.';
      this.profileFeedbackIsError = true;
    } finally {
      this.profileSaving = false;
      this.changeDetector.detectChanges();
    }
  }

  async saveProfessionalProfile(): Promise<void> {
    this.professionalSaving = true;
    this.profileFeedback = '';
    this.profileFeedbackIsError = false;
    try {
      const { data, error: authError } = await this.supabase.client.auth.getUser();
      if (authError) throw authError;
      if (!data.user) throw new Error('Inicia sesión nuevamente para guardar el perfil.');
      const { error } = await this.supabase.client.auth.updateUser({
        data: {
          ...data.user.user_metadata,
          specialty: this.profile.specialty.trim(),
          education: this.profile.education.trim(),
          credentials: this.profile.credentials.trim(),
          institution: this.profile.institution.trim(),
        },
      });
      if (error) throw error;
      this.profileFeedback = 'Información profesional guardada.';
    } catch (error) {
      this.profileFeedback = error instanceof Error ? error.message : 'No se pudo guardar la información profesional.';
      this.profileFeedbackIsError = true;
    } finally {
      this.professionalSaving = false;
      this.changeDetector.detectChanges();
    }
  }
  async signOut(): Promise<void> {
    this.mobileMenuOpen = false;
    await this.supabase.client.auth.signOut();
    await this.router.navigateByUrl('/login');
  }
}
