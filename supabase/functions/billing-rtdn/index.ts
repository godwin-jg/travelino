// Supabase Edge Function "billing-rtdn" (JWT verification OFF: Pub/Sub calls it).
// Google Play Real-time developer notifications, authenticated by the shared
// secret in ?token=. The code lives with the billing function. See
// docs/monetization.md.
import { createProductionDeps } from "../billing/deps.ts";
import { handleRtdn } from "../billing/rtdn.ts";

const deps = createProductionDeps(Deno.env);

Deno.serve((req) => handleRtdn(req, deps));
