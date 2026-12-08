import { Component, OnDestroy, OnInit } from '@angular/core';
import { Router } from '@angular/router';
import { IonContent } from '@ionic/angular';
import { SupabaseService } from '../core/supabase/supabase.service';

@Component({
  selector: 'app-landing',
  templateUrl: 'landing.page.html',
  styleUrls: ['landing.page.scss'],
  standalone: true,
  imports: [IonContent],
})
export class LandingPage implements OnInit, OnDestroy {
  private redirectTimer?: ReturnType<typeof setTimeout>;
  private destroyed = false;

  constructor(
    private readonly router: Router,
    private readonly supabase: SupabaseService,
  ) {}

  ngOnInit(): void {
    void this.restoreSession();
  }

  ngOnDestroy(): void {
    this.destroyed = true;
    if (this.redirectTimer) clearTimeout(this.redirectTimer);
  }

  private async restoreSession(): Promise<void> {
    try {
      const { data, error } = await this.supabase.client.auth.getSession();
      if (!error && data.session?.user) {
        const destination = await this.supabase.getDestinationForUser(data.session.user.id);
        if (!this.destroyed) {
          await this.router.navigateByUrl(destination, { replaceUrl: true });
        }
        return;
      }
    } catch {
      // If the stored session cannot be restored, continue to the normal login screen.
    }

    if (!this.destroyed) {
      this.redirectTimer = setTimeout(() => {
        void this.router.navigateByUrl('/login', { replaceUrl: true });
      }, 1800);
    }
  }
}
