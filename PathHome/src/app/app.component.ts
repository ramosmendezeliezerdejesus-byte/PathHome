import { Component } from '@angular/core';
import { App } from '@capacitor/app';
import { Capacitor } from '@capacitor/core';
import { IonApp, IonRouterOutlet } from '@ionic/angular';
import { Router } from '@angular/router';
import { SupabaseService } from './core/supabase/supabase.service';

@Component({
  selector: 'app-root',
  templateUrl: 'app.component.html',
  imports: [IonApp, IonRouterOutlet],
})
export class AppComponent {
  private readonly processedCallbacks = new Set<string>();

  constructor(private readonly router: Router, private readonly supabase: SupabaseService) {
    if (Capacitor.isNativePlatform()) {
      void this.registerNativeAuthCallbacks();
    }
  }

  private async registerNativeAuthCallbacks(): Promise<void> {
    await App.addListener('appUrlOpen', ({ url }) => void this.handleAuthCallback(url));
    const launch = await App.getLaunchUrl();
    if (launch?.url) await this.handleAuthCallback(launch.url);
  }

  private async handleAuthCallback(rawUrl: string): Promise<void> {
    if (this.processedCallbacks.has(rawUrl)) return;

    let callback: URL;
    try {
      callback = new URL(rawUrl);
    } catch {
      return;
    }

    if (callback.protocol !== 'com.pathhome.app:' || callback.hostname !== 'login-callback') return;
    this.processedCallbacks.add(rawUrl);

    const code = callback.searchParams.get('code');
    if (!code) {
      await this.router.navigateByUrl('/login', { replaceUrl: true });
      return;
    }

    try {
      const { error } = await this.supabase.client.auth.exchangeCodeForSession(code);
      await this.router.navigateByUrl(error ? '/login' : '/dashboard', { replaceUrl: true });
    } catch {
      await this.router.navigateByUrl('/login', { replaceUrl: true });
    }
  }
}
