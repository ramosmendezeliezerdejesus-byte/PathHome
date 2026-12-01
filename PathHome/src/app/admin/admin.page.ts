import { ChangeDetectorRef, Component } from '@angular/core';
import { Router } from '@angular/router';
import { IonContent, IonIcon } from '@ionic/angular';
import { DatePipe } from '@angular/common';
import { addIcons } from 'ionicons';
import { ReportExportService, ReportSection } from '../core/reports/report-export.service';
import {
  barChartOutline, businessOutline, calendarOutline, checkmarkCircleOutline,
  closeCircleOutline, documentTextOutline, folderOpenOutline, homeOutline,
  logOutOutline, peopleOutline, personCircleOutline, personOutline, refreshOutline,
  shieldCheckmarkOutline, timeOutline, menuOutline, closeOutline,
  addCircleOutline, createOutline, trashOutline,
} from 'ionicons/icons';
import {
  AdminUser,
  AdminVerificationRequest,
  AdminActivity,
  FamilyCase,
  SupabaseService,
} from '../core/supabase/supabase.service';

type AdminSection = 'solicitudes' | 'usuarios' | 'expedientes' | 'citas' | 'reportes' | 'actividad' | 'perfil';

@Component({
  selector: 'app-admin',
  standalone: true,
  imports: [IonContent, IonIcon, DatePipe],
  templateUrl: './admin.page.html',
  styleUrls: [
    './admin.page.scss',
    './admin.family-cases.scss',
    './admin.family-detail.scss',
    './admin.polish-shell.scss',
    './admin.polish-pages.scss',
    './admin.polish-details.scss',
    './admin.requests.scss',
    './admin.users.scss',
    './admin.dialogs.scss',
  ],
})
export class AdminPage {
  activeSection: AdminSection = 'solicitudes';
  mobileMenuOpen = false;
  requests: AdminVerificationRequest[] = [];
  users: AdminUser[] = [];
  roleDrafts: Record<string, AdminUser['account_type']> = {};
  roleSavingId: string | null = null;
  loading = true;
  working = false;
  error = '';
  notice = '';
  selectedRequest: AdminVerificationRequest | null = null;
  reviewChoice: 'aprobada' | 'rechazada' | null = null;
  documentUrl = '';
  documentLoadingId: string | null = null;
  documentError = '';
  documentErrorRequestId: string | null = null;
  documentPreviewFailed = false;
  familyCases: FamilyCase[] = [];
  selectedFamily: FamilyCase | null = null;
  familyDocumentUrl = '';
  activities: AdminActivity[] = [];
  operationalReport: ReportSection[] = [];
  reportBusy = false;
  reportError = '';

  readonly navigation: { id: AdminSection; label: string; icon: string }[] = [
    { id: 'solicitudes', label: 'Solicitudes', icon: 'home-outline' },
    { id: 'usuarios', label: 'Usuarios', icon: 'people-outline' },
    { id: 'expedientes', label: 'Expedientes', icon: 'folder-open-outline' },
    { id: 'citas', label: 'Citas', icon: 'calendar-outline' },
    { id: 'reportes', label: 'Reportes', icon: 'bar-chart-outline' },
    { id: 'actividad', label: 'Registro de actividades', icon: 'time-outline' },
    { id: 'perfil', label: 'Perfil', icon: 'person-circle-outline' },
  ];

  constructor(
    private readonly supabase: SupabaseService,
    private readonly router: Router,
    private readonly changeDetector: ChangeDetectorRef,
    private readonly reportExport: ReportExportService,
  ) {
    addIcons({
      barChartOutline, businessOutline, calendarOutline, checkmarkCircleOutline,
      closeCircleOutline, documentTextOutline, folderOpenOutline, homeOutline,
      logOutOutline, peopleOutline, personCircleOutline, personOutline, refreshOutline,
      shieldCheckmarkOutline, timeOutline, menuOutline, closeOutline,
      addCircleOutline, createOutline, trashOutline,
    });
    void this.loadData();
  }

  get pendingCount(): number {
    return this.requests.filter((request) => request.status === 'pendiente').length;
  }

  get approvedCount(): number {
    return this.requests.filter((request) => request.status === 'aprobada').length;
  }

  get rejectedCount(): number {
    return this.requests.filter((request) => request.status === 'rechazada').length;
  }

  get familyCount(): number {
    return this.users.filter((user) => user.account_type === 'familia').length;
  }

  get professionalCount(): number {
    return this.users.filter((user) => user.account_type === 'profesional').length;
  }

  get institutionCount(): number {
    return this.users.filter((user) => user.account_type === 'institucion').length;
  }

  setRoleDraft(userId: string, event: Event): void {
    const role = (event.target as HTMLSelectElement).value;
    if (role === 'familia' || role === 'profesional' || role === 'institucion') {
      this.roleDrafts[userId] = role;
    }
  }

  async changeUserRole(user: AdminUser): Promise<void> {
    const accountType = this.roleDrafts[user.id] ?? user.account_type;
    if (user.is_admin || accountType === user.account_type || this.roleSavingId) return;

    this.roleSavingId = user.id;
    this.error = '';
    this.notice = '';
    this.changeDetector.markForCheck();
    try {
      await this.supabase.changeAdminUserRole(user.id, accountType);
      this.users = await this.supabase.listAdminUsers();
      delete this.roleDrafts[user.id];
      this.notice = accountType === 'familia'
        ? `El rol de ${user.full_name} cambió a familia solicitante.`
        : `El rol de ${user.full_name} cambió a ${this.roleLabel(accountType)}. Para acceder a ese apartado deberá tener su verificación aprobada.`;
    } catch (error) {
      this.error = error instanceof Error ? error.message : 'No se pudo cambiar el rol de esta persona.';
    } finally {
      this.roleSavingId = null;
      this.changeDetector.markForCheck();
    }
  }

  get familyDocumentCount(): number {
    return this.familyCases.reduce((total, family) => total + family.documents.length, 0);
  }

  async loadData(): Promise<void> {
    this.loading = true;
    this.error = '';
    try {
      const [requests, users] = await Promise.all([
        this.supabase.listAdminVerificationRequests(),
        this.supabase.listAdminUsers(),
      ]);
      this.requests = requests;
      this.users = users;
      if (this.activeSection === 'expedientes') this.familyCases = await this.supabase.listAdminFamilyCases();
      this.changeDetector.markForCheck();
    } catch (error) {
      this.error = error instanceof Error
        ? error.message
        : 'No se pudieron cargar los datos administrativos.';
      this.changeDetector.markForCheck();
    } finally {
      this.loading = false;
      this.changeDetector.markForCheck();
    }
  }

  selectSection(section: AdminSection): void {
    this.activeSection = section;
    this.mobileMenuOpen = false;
    this.notice = '';
    if (section === 'expedientes') void this.loadFamilyCases();
    if (section === 'actividad') void this.loadActivities();
  }

  async loadActivities(): Promise<void> {
    this.loading = true;
    this.error = '';
    this.changeDetector.markForCheck();
    try { this.activities = await this.supabase.listAdminActivities(); }
    catch (error) { this.error = error instanceof Error ? error.message : 'No se pudo cargar el registro de actividades.'; }
    finally { this.loading = false; this.changeDetector.markForCheck(); }
  }

  async downloadOperationalReport(format: 'pdf' | 'excel'): Promise<void> {
    this.reportBusy = true; this.reportError = ''; this.changeDetector.markForCheck();
    try {
      const data = await this.supabase.getAdminOperationalReport();
      const titles: Record<string, string> = { solicitudes: 'Solicitudes', documentos: 'Documentos', citas: 'Citas', procesos: 'Procesos', ninos: 'Niños publicados', entregados: 'Niños entregados a familias' };
      this.operationalReport = Object.entries(titles).map(([key, name]) => ({ name, rows: data[key] ?? [] }));
      if (format === 'pdf') await this.reportExport.exportPdf('Reporte operativo', 'Solicitudes, documentos, citas y procesos institucionales', this.operationalReport);
      else await this.reportExport.exportExcel('Reporte operativo', 'Solicitudes, documentos, citas y procesos institucionales', this.operationalReport);
    } catch (error) { this.reportError = error instanceof Error ? error.message : 'No se pudo generar el reporte. Revisa la migración de reportes en Supabase.'; }
    finally { this.reportBusy = false; this.changeDetector.markForCheck(); }
  }

  activityLabel(activity: AdminActivity): string {
    const labels: Record<string, string> = { INSERT: 'Creó', UPDATE: 'Actualizó', DELETE: 'Eliminó' };
    const entities: Record<string, string> = { verification_requests: 'una solicitud de verificación', profiles: 'un perfil', family_cases: 'un expediente familiar', family_documents: 'un documento familiar', family_applications: 'un formulario de solicitud', family_appointments: 'una cita', family_psych_reports: 'un informe psicológico', institution_children: 'un perfil de niño', child_interest_cases: 'un caso de interés familiar', child_case_reports: 'un informe de caso' };
    return `${labels[activity.action] ?? activity.action} ${entities[activity.entity] ?? activity.entity}`;
  }

  activityDetails(activity: AdminActivity): string {
    return Object.entries(activity.details ?? {}).filter(([key, value]) => value !== null && !['id', 'family_id', 'user_id'].includes(key)).map(([key, value]) => `${key}: ${Array.isArray(value) ? value.join(', ') : String(value)}`).join(' · ');
  }

  toggleMobileMenu(): void {
    this.mobileMenuOpen = !this.mobileMenuOpen;
  }

  private async loadFamilyCases(): Promise<void> {
    this.loading = true;
    this.error = '';
    this.changeDetector.markForCheck();
    try { this.familyCases = await this.supabase.listAdminFamilyCases(); }
    catch (error) { this.error = error instanceof Error ? error.message : 'No se pudieron cargar los expedientes familiares. Ejecuta la migración de Supabase.'; }
    finally {
      this.loading = false;
      this.changeDetector.markForCheck();
    }
  }

  async openFamilyDocument(path: string): Promise<void> {
    try {
      this.familyDocumentUrl = await this.supabase.getFamilyDocumentUrl(path);
      window.open(this.familyDocumentUrl, '_blank', 'noopener');
    }
    catch (error) { this.error = error instanceof Error ? error.message : 'No se pudo abrir el documento.'; }
  }

  roleLabel(role: AdminUser['account_type'] | AdminVerificationRequest['account_type']): string {
    if (role === 'profesional') return 'Psicólogo/a especializado/a';
    if (role === 'institucion') return 'Personal de la institución';
    return 'Familia solicitante';
  }

  roleIcon(role: AdminUser['account_type'] | AdminVerificationRequest['account_type']): string {
    if (role === 'profesional') return 'person-outline';
    if (role === 'institucion') return 'business-outline';
    return 'people-outline';
  }

  statusLabel(status: AdminVerificationRequest['status'] | AdminUser['verification_status']): string {
    if (status === 'aprobada') return 'Aprobada';
    if (status === 'rechazada') return 'Rechazada';
    if (status === 'pendiente') return 'Pendiente';
    return 'Sin solicitud';
  }

  formatDate(value: string): string {
    return new Date(value).toLocaleDateString('es-DO', {
      day: 'numeric', month: 'short', year: 'numeric',
    });
  }

  askReview(request: AdminVerificationRequest, choice: 'aprobada' | 'rechazada'): void {
    this.selectedRequest = request;
    this.reviewChoice = choice;
  }

  closeReview(): void {
    if (this.working) return;
    this.selectedRequest = null;
    this.reviewChoice = null;
  }

  async confirmReview(): Promise<void> {
    if (!this.selectedRequest || !this.reviewChoice || this.working) return;
    this.working = true;
    this.error = '';
    try {
      await this.supabase.reviewVerificationRequest(this.selectedRequest.id, this.reviewChoice);
      this.notice = this.reviewChoice === 'aprobada'
        ? 'Solicitud aprobada. El acceso al apartado correspondiente ya está habilitado.'
        : 'Solicitud rechazada. El acceso al apartado profesional o institucional sigue bloqueado.';
      this.selectedRequest = null;
      this.reviewChoice = null;
      this.changeDetector.markForCheck();
      await this.loadData();
    } catch (error) {
      this.error = error instanceof Error ? error.message : 'No se pudo guardar la revisión.';
      this.changeDetector.markForCheck();
    } finally {
      this.working = false;
      this.changeDetector.markForCheck();
    }
  }

  async openDocument(request: AdminVerificationRequest): Promise<void> {
    this.documentLoadingId = request.id;
    this.documentError = '';
    this.documentErrorRequestId = null;
    this.documentPreviewFailed = false;
    this.documentUrl = '';
    let timeoutId: ReturnType<typeof setTimeout> | undefined;
    try {
      const url = await Promise.race([
        this.supabase.getVerificationDocumentUrl(request.document_path),
        new Promise<never>((_, reject) => {
          timeoutId = setTimeout(
            () => reject(new Error('Supabase tardó demasiado en preparar el documento. Comprueba la conexión e inténtalo otra vez.')),
            15000,
          );
        }),
      ]);
      this.documentUrl = url;
      this.changeDetector.markForCheck();
    } catch (error) {
      this.documentErrorRequestId = request.id;
      this.documentError = error instanceof Error
        ? error.message
        : 'No se pudo abrir el documento privado.';
      this.changeDetector.markForCheck();
    } finally {
      if (timeoutId) clearTimeout(timeoutId);
      this.documentLoadingId = null;
      this.changeDetector.markForCheck();
    }
  }

  closeDocument(): void {
    this.documentUrl = '';
    this.documentPreviewFailed = false;
  }

  onDocumentPreviewError(): void {
    this.documentPreviewFailed = true;
  }

  async signOut(): Promise<void> {
    await this.supabase.client.auth.signOut();
    await this.router.navigateByUrl('/login', { replaceUrl: true });
  }
}
