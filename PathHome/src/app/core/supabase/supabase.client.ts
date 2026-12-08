import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import { Capacitor } from '@capacitor/core';
import { Preferences } from '@capacitor/preferences';
import { environment } from '../../../environments/environment';

let client: SupabaseClient | null = null;

const nativeAuthStorage = {
  async getItem(key: string): Promise<string | null> {
    try {
      const { value } = await Preferences.get({ key });
      if (value !== null) return value;
    } catch {
      // Fall back to an earlier WebView session if native storage is unavailable.
    }

    try {
      const legacyValue = localStorage.getItem(key);
      if (legacyValue !== null) {
        try {
          await Preferences.set({ key, value: legacyValue });
          localStorage.removeItem(key);
        } catch {
          // Keep using the legacy value for this read if migration cannot finish.
        }
      }
      return legacyValue;
    } catch {
      return null;
    }
  },
  async setItem(key: string, value: string): Promise<void> {
    await Preferences.set({ key, value });
    try {
      localStorage.removeItem(key);
    } catch {
      // Native storage is the source of truth on Android.
    }
  },
  async removeItem(key: string): Promise<void> {
    await Preferences.remove({ key });
    try {
      localStorage.removeItem(key);
    } catch {
      // The native session has already been removed.
    }
  },
};

export function isSupabaseConfigured(): boolean {
  return Boolean(environment.supabaseUrl && environment.supabasePublishableKey);
}

/** Returns the shared Supabase client, or null until project credentials are configured. */
export function getSupabaseClient(): SupabaseClient | null {
  if (!isSupabaseConfigured()) {
    return null;
  }

  client ??= createClient(environment.supabaseUrl, environment.supabasePublishableKey, {
    // Android uses durable native preferences; web keeps Supabase's localStorage.
    auth: {
      flowType: 'pkce',
      persistSession: true,
      autoRefreshToken: true,
      ...(Capacitor.isNativePlatform() ? { storage: nativeAuthStorage } : {}),
    },
  });
  return client;
}
