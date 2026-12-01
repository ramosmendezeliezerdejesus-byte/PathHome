import { Component, EventEmitter, Input, Output } from '@angular/core';
import { FormsModule } from '@angular/forms';

export interface AppointmentSchedulerFamilyOption { id: string; label: string; }
export interface AppointmentSchedulerDraft { familyId: string; date: string; time: string; location: string; note: string; }

@Component({
  selector: 'app-appointment-scheduler',
  standalone: true,
  imports: [FormsModule],
  templateUrl: './appointment-scheduler.component.html',
  styleUrl: './appointment-scheduler.component.scss',
})
export class AppointmentSchedulerComponent {
  private readonly appointmentTimeZone = 'America/Santo_Domingo';
  @Input() title = 'Agendar cita';
  @Input() description = 'Selecciona la familia y los detalles de la cita.';
  @Input() familyOptions: AppointmentSchedulerFamilyOption[] = [];
  @Input() familyId = '';
  @Input() familyLabel = '';
  @Input() date = '';
  @Input() allowExistingDate = false;
  @Input() time = '';
  @Input() location = '';
  @Input() locationReadOnly = false;
  @Input() locationLabel = 'Dirección del lugar de la cita';
  @Input() note = '';
  @Input() submitLabel = 'Agendar y avisar a la familia';
  @Input() feedback = '';
  @Input() busy = false;
  @Output() familyIdChange = new EventEmitter<string>();
  @Output() dateChange = new EventEmitter<string>();
  @Output() timeChange = new EventEmitter<string>();
  @Output() locationChange = new EventEmitter<string>();
  @Output() noteChange = new EventEmitter<string>();
  @Output() scheduleRequested = new EventEmitter<AppointmentSchedulerDraft>();

  get todayDate(): string { return this.currentDateTime.date; }

  get minimumTime(): string {
    const current = this.currentDateTime;
    const nextMinute = new Date(Date.UTC(2000, 0, 1, current.hours, current.minutes + 1));
    if (nextMinute.getUTCDate() !== 1) return '23:59';
    return `${String(nextMinute.getUTCHours()).padStart(2, '0')}:${String(nextMinute.getUTCMinutes()).padStart(2, '0')}`;
  }

  get dateTimeError(): string {
    if (!this.date) return '';
    if (!this.allowExistingDate && this.date < this.todayDate) return 'Selecciona hoy o una fecha futura.';
    if (this.date !== this.todayDate || !this.time) return '';
    const current = this.currentDateTime;
    return this.time <= current.time ? 'La hora seleccionada ya pasó. Elige una hora futura.' : '';
  }

  submit(): void {
    if (!this.date || !this.time || !this.location.trim() || this.dateTimeError || (this.familyOptions.length > 0 && !this.familyId) || this.busy) return;
    this.scheduleRequested.emit({ familyId: this.familyId, date: this.date, time: this.time, location: this.location.trim(), note: this.note });
  }

  private get currentDateTime(): { date: string; time: string; hours: number; minutes: number } {
    const parts = new Intl.DateTimeFormat('en-CA', {
      timeZone: this.appointmentTimeZone,
      year: 'numeric', month: '2-digit', day: '2-digit',
      hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
    }).formatToParts(new Date());
    const value = (type: string) => parts.find((part) => part.type === type)?.value ?? '00';
    const year = value('year');
    const month = value('month');
    const day = value('day');
    const hours = Number(value('hour'));
    const minutes = Number(value('minute'));
    return { date: `${year}-${month}-${day}`, time: `${String(hours).padStart(2, '0')}:${String(minutes).padStart(2, '0')}`, hours, minutes };
  }
}
