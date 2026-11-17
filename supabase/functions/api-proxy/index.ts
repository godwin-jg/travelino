// Supabase Edge Function "api-proxy". See docs/api-proxy.md.
import { createProductionDeps } from "./deps.ts";
import { handle } from "./handler.ts";

const deps = createProductionDeps(Deno.env);

Deno.serve((req) => handle(req, deps));
