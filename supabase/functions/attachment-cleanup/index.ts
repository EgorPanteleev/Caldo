import { cleanup } from "./sweep.ts";

Deno.serve(cleanup({
  url: Deno.env.get("SUPABASE_URL") ?? "",
  serviceKey: Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
  secret: Deno.env.get("ATTACHMENT_CLEANUP_SECRET") ?? "",
}));
