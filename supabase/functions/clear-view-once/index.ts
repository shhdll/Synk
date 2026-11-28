// Deletes view-once photos and voice messages from storage once they're
// due (everyone opened them, 14 days passed, or they were deleted), then
// marks them cleared. Run every 15 minutes by the clear-view-once-files
// cron job (supabase/migrations/20261128100000_clear_view_once_files.sql),
// with the push function's webhook secret.
import { createClient } from "npm:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL");
const SUPABASE_SECRET_KEYS = Deno.env.get("SUPABASE_SECRET_KEYS");
const SUPABASE_SERVICE_ROLE_KEY = SUPABASE_SECRET_KEYS
  ? (JSON.parse(SUPABASE_SECRET_KEYS) as Record<string, string>).default
  : Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
const PROMOTION_WEBHOOK_SECRET = Deno.env.get("PROMOTION_WEBHOOK_SECRET");

// Per round; a run stops after MAX_ROUNDS and the next run continues.
const BATCH = 100;
const MAX_ROUNDS = 20;

const admin = SUPABASE_URL && SUPABASE_SERVICE_ROLE_KEY
  ? createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, {
    auth: { autoRefreshToken: false, persistSession: false },
  })
  : null;

type Due = {
  messages: { id: string; image_path: string | null; audio_path: string | null }[];
  files: { path: string; bucket: "chat-photos" | "chat-voice" }[];
};

function jsonResponse(body: Record<string, unknown>, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

function secureEquals(actual: string | null, expected: string): boolean {
  if (actual === null || actual.length !== expected.length) return false;
  let difference = 0;
  for (let index = 0; index < actual.length; index++) {
    difference |= actual.charCodeAt(index) ^ expected.charCodeAt(index);
  }
  return difference === 0;
}

// Missing files aren't an error, so this is safe to repeat.
async function removeAll(bucket: string, paths: string[]): Promise<void> {
  if (!paths.length) return;
  const { error } = await admin!.storage.from(bucket).remove(paths);
  if (error) throw error;
}

Deno.serve(async (request: Request) => {
  if (request.method !== "POST") {
    return jsonResponse({ error: "method_not_allowed" }, 405);
  }
  if (!admin || !PROMOTION_WEBHOOK_SECRET) {
    console.error("clear-view-once is missing server configuration.");
    return jsonResponse({ error: "server_misconfigured" }, 500);
  }
  if (!secureEquals(
    request.headers.get("x-waitlist-push-secret"),
    PROMOTION_WEBHOOK_SECRET,
  )) {
    return jsonResponse({ error: "unauthorized" }, 401);
  }

  let messages = 0;
  let files = 0;
  try {
    for (let round = 0; round < MAX_ROUNDS; round++) {
      const { data, error } = await admin.rpc("view_once_files_to_clear", {
        max_rows: BATCH,
      });
      if (error) throw error;
      const due = data as Due;
      if (!due.messages.length && !due.files.length) break;

      const photos = new Set<string>();
      const voice = new Set<string>();
      for (const m of due.messages) {
        if (m.image_path) photos.add(m.image_path);
        if (m.audio_path) voice.add(m.audio_path);
      }
      for (const f of due.files) {
        (f.bucket === "chat-photos" ? photos : voice).add(f.path);
      }

      await removeAll("chat-photos", [...photos]);
      await removeAll("chat-voice", [...voice]);

      const { error: markError } = await admin.rpc("mark_view_once_cleared", {
        message_ids: due.messages.map((m) => m.id),
        file_paths: due.files.map((f) => f.path),
      });
      if (markError) throw markError;

      messages += due.messages.length;
      files += due.files.length;
      if (due.messages.length < BATCH && due.files.length < BATCH) break;
    }
  } catch (error) {
    console.error(
      "Could not clear view-once files:",
      error instanceof Error ? error.message : error,
    );
    return jsonResponse({ error: "clear_failed", messages, files }, 500);
  }

  return jsonResponse({ ok: true, messages, files });
});
