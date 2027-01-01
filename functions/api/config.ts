import { json } from "../_shared/http.ts";
import type { Env } from "../_shared/db.ts";

export const onRequestGet: PagesFunction<Env> = ({ env }) =>
  json({ url: env.SUPABASE_URL, publishableKey: env.SUPABASE_PUBLISHABLE_KEY });
