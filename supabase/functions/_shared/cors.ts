// Lets the web app (a browser, unlike the iOS app) call a function: answers
// the CORS preflight and stamps CORS headers on every reply. Auth is still
// the function's own JWT check; CORS only decides which pages may ask.
// ponytail: "*" while the web origin isn't settled; pin it once hosting is.
const CORS = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers": "authorization, x-client-info, apikey, content-type",
  "access-control-allow-methods": "POST, OPTIONS",
};

export function withCors(handler: (req: Request) => Promise<Response>) {
  return async (req: Request) => {
    if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
    const res = await handler(req);
    const headers = new Headers(res.headers);
    for (const [k, v] of Object.entries(CORS)) headers.set(k, v);
    return new Response(res.body, { status: res.status, headers });
  };
}
