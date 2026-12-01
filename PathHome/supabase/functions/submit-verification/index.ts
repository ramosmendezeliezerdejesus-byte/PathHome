import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  if (request.method !== 'POST') return respond({ error: 'Método no permitido.' }, 405);

  try {
    const form = await request.formData();
    const userId = String(form.get('userId') ?? '');
    const accountType = String(form.get('accountType') ?? '');
    const verificationCode = String(form.get('verificationCode') ?? '').trim();
    const submissionToken = String(form.get('submissionToken') ?? '');
    const file = form.get('file');

    if (!/^[0-9a-f-]{36}$/i.test(userId) || !['institucion', 'profesional'].includes(accountType)) {
      return respond({ error: 'Los datos del registro no son válidos.' }, 400);
    }
    if (!(file instanceof File) || !file.type.startsWith('image/') || file.size > 10 * 1024 * 1024) {
      return respond({ error: 'El documento debe ser una imagen de hasta 10 MB.' }, 400);
    }

    const url = Deno.env.get('SUPABASE_URL');
    const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
    if (!url || !serviceKey) throw new Error('Falta configurar el acceso interno de Supabase.');
    const admin = createClient(url, serviceKey, { auth: { autoRefreshToken: false, persistSession: false } });
    const { data: userData, error: userError } = await admin.auth.admin.getUserById(userId);
    const user = userData.user;
    const accountTypeMatches = user?.user_metadata?.account_type === accountType;
    const submissionTokenMatches = user?.user_metadata?.verification_submission_token === submissionToken;
    if (userError || !user || !accountTypeMatches || !submissionTokenMatches) {
      console.error('Verification registration validation failed', {
        userFound: Boolean(user),
        accountTypeMatches,
        submissionTokenMatches,
      });
      return respond({ error: 'No se pudo validar el registro. Vuelve a enviar la solicitud.' }, 403);
    }

    const { data: existing, error: existingError } = await admin.from('verification_requests')
      .select('id').eq('user_id', userId).eq('status', 'pendiente').maybeSingle();
    if (existingError) throw existingError;
    if (existing) return respond({ error: 'Ya hay una solicitud pendiente para esta cuenta.' }, 409);

    const safeName = file.name.replace(/[^a-zA-Z0-9._-]/g, '_') || 'documento';
    const documentPath = `${userId}/${crypto.randomUUID()}-${safeName}`;
    const { error: uploadError } = await admin.storage.from('verification-documents').upload(documentPath, file, {
      contentType: file.type,
      upsert: false,
    });
    if (uploadError) throw uploadError;

    const { error: requestError } = await admin.from('verification_requests').insert({
      user_id: userId,
      account_type: accountType,
      verification_code: verificationCode || null,
      document_path: documentPath,
      status: 'pendiente',
    });
    if (requestError) {
      await admin.storage.from('verification-documents').remove([documentPath]);
      throw requestError;
    }

    return respond({ ok: true }, 200);
  } catch (error) {
    const message = error instanceof Error
      ? error.message
      : error && typeof error === 'object' && 'message' in error && typeof error.message === 'string'
        ? error.message
        : 'No se pudo enviar el documento por un error inesperado.';
    console.error('Verification document submission failed:', message);
    return respond({ error: message }, 400);
  }
});

function respond(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}
