// Supabase Edge Function "admob-ssv" (JWT verification OFF: AdMob calls it).
// Rewarded-ad server-side verification. See docs/monetization.md.
import { createProductionDeps } from "./deps.ts";
import { handleSsv } from "./handler.ts";

const deps = createProductionDeps(Deno.env);

Deno.serve((req) => handleSsv(req, deps));
