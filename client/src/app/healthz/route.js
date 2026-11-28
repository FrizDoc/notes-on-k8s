// Liveness/readiness endpoint for Kubernetes probes.
// Kept outside /api because /api/* is rewritten to the backend.
export const dynamic = "force-dynamic";

export function GET() {
  return new Response("ok", { status: 200 });
}
