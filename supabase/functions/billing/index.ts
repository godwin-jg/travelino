// Supabase Edge Function "billing" (JWT verification on). See docs/monetization.md.
import { createProductionDeps } from "./deps.ts";
import { handleBilling } from "./verify.ts";

const deps = createProductionDeps(Deno.env);

Deno.serve((req) => handleBilling(req, deps));
