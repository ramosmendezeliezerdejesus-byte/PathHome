import { ChangeDetectorRef, Component, EventEmitter, Input, Output } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { AccountType } from './registro-tipos.component';
import { SupabaseService } from '../core/supabase/supabase.service';

@Component({
  selector: 'app-registro-verificacion',
  templateUrl: './registro-verificacion.component.html',
  styleUrls: ['./registro-verificacion.component.scss'],
  standalone: true,
  imports: [FormsModule],
})
export class RegistroVerificacionComponent {
  @Input({ required: true }) tipo: AccountType = 'institucion';
  @Output() volver = new EventEmitter<void>();
  @Output() enviado = new EventEmitter<string>();
  validado = false;
  nombre = '';
  correo = '';
  cedula = '';
  codigo = '';
  contrasena = '';
  nombreFoto = '';
  fotoDemo = false;
  archivo: File | null = null;
  procesando = false;
  aviso = '';
  private usuarioId: string | null = null;
  private submissionToken: string | null = null;

  constructor(
    private readonly supabase: SupabaseService,
    private readonly changeDetector: ChangeDetectorRef,
  ) {}

  correoValido(value: string): boolean {
    return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value.trim());
  }

  cedulaValida(value: string): boolean {
    return /^\d{3}-\d{7}-\d$/.test(value.trim());
  }

  contrasenaValida(value: string): boolean {
    return /^(?=.*[A-Z])(?=.*\d).{8,}$/.test(value);
  }

  seleccionarFoto(event: Event): void {
    const input = event.target as HTMLInputElement;
    const file = input.files?.[0];
    if (!file) return;

    if (!file.type.startsWith('image/')) {
      this.archivo = null;
      this.nombreFoto = '';
      this.aviso = 'Selecciona un archivo de imagen.';
      return;
    }

    this.archivo = file;
    this.nombreFoto = file.name;
    this.fotoDemo = false;
    this.aviso = '';
  }

  usarFotoDemo(): void {
    this.nombreFoto = 'Foto de ejemplo (demo)';
    this.fotoDemo = true;
    this.archivo = null;
  }

  enviarSolicitud(): void {
    this.validado = true;
    this.aviso = '';
    if (
      this.nombre.trim() &&
      this.correoValido(this.correo) &&
      this.cedulaValida(this.cedula) &&
      this.contrasenaValida(this.contrasena) &&
      (this.fotoDemo || this.archivo)
    ) {
      if (this.fotoDemo || !this.archivo) {
        this.aviso = 'La foto de ejemplo es solo visual. Selecciona tu propio documento para enviarlo.';
        return;
      }

      void this.enviarSolicitudASupabase();
    }
  }

  private async enviarSolicitudASupabase(): Promise<void> {
    const accountType = this.tipo;
    if (accountType === 'familia') {
      this.aviso = 'Este formulario solo sirve para instituciones y profesionales.';
      return;
    }

    this.procesando = true;

    try {
      if (!this.usuarioId) {
        const { data: sessionData } = await this.supabase.client.auth.getSession();
        const currentUser = sessionData.session?.user;

        if (currentUser) {
          if (currentUser.email?.toLowerCase() !== this.correo.trim().toLowerCase()) {
            throw new Error('Hay una sesión abierta con otro correo. Cierra esa sesión o usa el correo de la cuenta activa.');
          }

          this.usuarioId = currentUser.id;
        } else {
          this.submissionToken = crypto.randomUUID();
          const { data, error } = await this.supabase.client.auth.signUp({
            email: this.correo.trim(),
            password: this.contrasena,
            options: {
              data: {
                account_type: this.tipo,
                full_name: this.nombre.trim(),
                national_id: this.cedula.trim(),
                phone: '',
                verification_submission_token: this.submissionToken,
              },
              emailRedirectTo: `${window.location.origin}/login`,
            },
          });

          if (error) throw error;

          if (!data.session || !data.user) {
            if (!data.user || !this.submissionToken) {
              throw new Error('No se pudo completar el registro. Verifica el correo o intenta iniciar sesión.');
            }
            this.usuarioId = data.user.id;
          } else {
            this.usuarioId = data.user.id;
          }
        }
      }

      const userId = this.usuarioId;
      if (!userId) {
        throw new Error('No se pudo identificar la cuenta. Inicia sesión e inténtalo otra vez.');
      }

      if (this.submissionToken) {
        const formData = new FormData();
        formData.set('userId', userId);
        formData.set('accountType', accountType);
        formData.set('verificationCode', this.codigo);
        formData.set('submissionToken', this.submissionToken);
        formData.set('file', this.archivo!);
        const { error } = await this.supabase.client.functions.invoke('submit-verification', { body: formData });
        if (error) throw error;
        this.aviso = 'Enviamos la confirmación del correo y tu documento al administrador. La revisión puede avanzar mientras confirmas tu correo; para acceder necesitarás tener ambas cosas aprobadas.';
        this.submissionToken = null;
      } else {
        await this.supabase.submitVerification({
          userId,
          accountType,
          verificationCode: this.codigo,
          file: this.archivo!,
        });
      }

      this.enviado.emit(this.aviso || 'Tu documento se envió al administrador. Confirma tu correo y espera la aprobación para acceder.');
    } catch (error) {
      this.aviso = await this.mensajeErrorSolicitud(error);
      this.changeDetector.markForCheck();
    } finally {
      this.procesando = false;
      this.changeDetector.markForCheck();
    }
  }

  private async mensajeErrorSolicitud(error: unknown): Promise<string> {
    if (error && typeof error === 'object' && 'context' in error) {
      const context = error.context;
      if (context instanceof Response) {
        try {
          const body = await context.clone().json() as { error?: unknown };
          if (typeof body.error === 'string') return body.error;
        } catch {
          // Use the original client message if the response is not JSON.
        }
      }
    }
    return error instanceof Error ? error.message : 'No se pudo enviar la solicitud.';
  }
}
