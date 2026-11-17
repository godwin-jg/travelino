import { assert, assertEquals, assertFalse, assertStringIncludes } from "@std/assert";
import { UpstreamTimeout } from "./http.ts";
import { DEFAULT_MAX_OUTPUT_TOKENS, MAX_BODY_BYTES } from "./routes/gemini.ts";
import { errorBody, GEMINI_KEY, GOOD_TOKEN, harness, jsonOk } from "./testing.ts";
import type { FetchCall } from "./testing.ts";

const GEN = "/gemini/v1beta/models/plan:generateContent";

/** A body shaped like google_generative_ai 0.4.7's generateContent request. */
function sdkBody(extra: Record<string, unknown> = {}, model = "models/plan") {
  return JSON.stringify({
    model,
    contents: [{ role: "user", parts: [{ text: "Plan a day in Lisbon" }] }],
    generationConfig: { responseMimeType: "application/json", maxOutputTokens: 1500 },
    ...extra,
  });
}

const okGemini = () =>
  jsonOk({ candidates: [{ content: { parts: [{ text: "{}" }] } }], usageMetadata: {} });

function sentBody(call: FetchCall): Record<string, unknown> {
  return JSON.parse(call.body ?? "{}");
}

// --- model mapping -------------------------------------------------------------

Deno.test("gemini: logical names map to secret model ids (with defaults)", async () => {
  const h = harness({
    upstream: okGemini,
    env: { AI_MODEL_PLAN: "gemini-3-flash-preview", AI_MODEL_EXPERT: "models/gemini-2.5-pro" },
  });
  const expected: [string, string, string][] = [
    ["plan", "gemini-3-flash-preview", "gemini_heavy"],
    ["plan_backup", "gemini-2.5-flash", "gemini_heavy"],
    ["expert", "gemini-2.5-pro", "gemini_heavy"],
    ["workhorse", "gemini-2.5-flash", "gemini_light"],
    ["budget", "gemini-2.5-flash-lite", "gemini_light"],
  ];
  for (const [logical, real, bucket] of expected) {
    const res = await h.request(`/gemini/v1beta/models/${logical}:generateContent?key=CLIENT`, {
      method: "POST",
      body: sdkBody({}, `models/${logical}`),
      headers: { "x-goog-api-key": "placeholder", "content-type": "application/json" },
    });
    assertEquals(res.status, 200, logical);
    await res.body?.cancel();
    const call = h.calls.at(-1)!;
    assertEquals(
      call.url.toString(),
      `https://generativelanguage.googleapis.com/v1beta/models/${real}:generateContent`,
    );
    assertEquals(call.method, "POST");
    assertEquals(call.headers.get("x-goog-api-key"), GEMINI_KEY);
    assertEquals(call.headers.has("authorization"), false);
    assertEquals(sentBody(call).model, `models/${real}`);
    assertEquals(h.quota.calls.at(-1)!.bucket, bucket);
  }
  assertEquals(h.quota.net("gemini_heavy"), 3);
  assertEquals(h.quota.net("gemini_light"), 2);
});

Deno.test("gemini: unknown model or non-generate method -> 404, nothing charged", async () => {
  const h = harness({ upstream: okGemini });
  for (
    const path of [
      "/gemini/v1beta/models/gemini-2.5-pro:generateContent",
      "/gemini/v1beta/models/constructor:generateContent",
      "/gemini/v1beta/models/plan:countTokens",
      "/gemini/v1/models/plan:generateContent",
      "/gemini/v1beta/tunedModels/plan:generateContent",
    ]
  ) {
    const res = await h.request(path, { method: "POST", body: sdkBody() });
    assertEquals(res.status, 404, path);
    assertEquals((await errorBody(res)).reason, "not_found");
  }
  assertEquals(h.calls.length, 0);
  assertEquals(h.quota.calls.length, 0);
});

Deno.test("gemini: a percent-encoded colon still routes", async () => {
  const h = harness({ upstream: okGemini });
  const res = await h.request("/gemini/v1beta/models/budget%3AgenerateContent", {
    method: "POST",
    body: sdkBody(),
  });
  assertEquals(res.status, 200);
  await res.body?.cancel();
});

Deno.test("gemini: an unusable model secret -> 503 not_configured", async () => {
  const h = harness({ env: { AI_MODEL_PLAN: "../../evil?x=" } });
  const res = await h.request(GEN, { method: "POST", body: sdkBody() });
  assertEquals(res.status, 503);
  assertEquals((await errorBody(res)).reason, "not_configured");
  const h2 = harness({ env: { GEMINI_API_KEY: undefined } });
  const res2 = await h2.request(GEN, { method: "POST", body: sdkBody() });
  assertEquals(res2.status, 503);
  await res2.body?.cancel();
  assertEquals(h.quota.calls.length + h2.quota.calls.length, 0);
});

// --- body checks -----------------------------------------------------------------

Deno.test("gemini: maxOutputTokens is clamped to AI_MAX_OUTPUT_TOKENS (default 32768)", async () => {
  const h = harness({ upstream: okGemini });
  const send = async (generationConfig: unknown) => {
    const res = await h.request(GEN, {
      method: "POST",
      body: sdkBody(
        generationConfig === undefined ? { generationConfig: undefined } : { generationConfig },
      ),
    });
    assertEquals(res.status, 200);
    await res.body?.cancel();
    return sentBody(h.calls.at(-1)!).generationConfig as Record<string, unknown>;
  };
  assertEquals((await send({ maxOutputTokens: 65536 })).maxOutputTokens, DEFAULT_MAX_OUTPUT_TOKENS);
  assertEquals((await send({ maxOutputTokens: 1500 })).maxOutputTokens, 1500);
  assertEquals(
    (await send({ maxOutputTokens: "99999" })).maxOutputTokens,
    DEFAULT_MAX_OUTPUT_TOKENS,
  );
  assertEquals((await send({ maxOutputTokens: -1 })).maxOutputTokens, DEFAULT_MAX_OUTPUT_TOKENS);
  assertEquals((await send(undefined)).maxOutputTokens, DEFAULT_MAX_OUTPUT_TOKENS);
  const kept = await send({ responseMimeType: "application/json", temperature: 0.4 });
  assertEquals(kept.responseMimeType, "application/json");
  assertEquals(kept.temperature, 0.4);
  assertEquals((await send({ candidateCount: 4 })).candidateCount, 1);

  const small = harness({ upstream: okGemini, env: { AI_MAX_OUTPUT_TOKENS: "4096" } });
  const res = await small.request(GEN, {
    method: "POST",
    body: sdkBody({ generationConfig: { maxOutputTokens: 8192 } }),
  });
  await res.body?.cancel();
  assertEquals(
    (sentBody(small.calls[0]).generationConfig as Record<string, unknown>).maxOutputTokens,
    4096,
  );
});

Deno.test("gemini: body over 256 KB -> 413 too_large, nothing charged", async () => {
  const h = harness({ upstream: okGemini });
  const big = sdkBody({ contents: [{ parts: [{ text: "x".repeat(MAX_BODY_BYTES) }] }] });
  const res = await h.request(GEN, { method: "POST", body: big });
  assertEquals(res.status, 413);
  assertEquals((await errorBody(res)).reason, "too_large");

  // Streamed body without a usable Content-Length is cut off as well.
  const stream = new ReadableStream<Uint8Array>({
    start(c) {
      c.enqueue(new TextEncoder().encode(big));
      c.close();
    },
  });
  const res2 = await h.request(GEN, { method: "POST", body: stream });
  assertEquals(res2.status, 413);
  await res2.body?.cancel();
  assertEquals(h.quota.calls.length, 0);
  assertEquals(h.calls.length, 0);
});

Deno.test("gemini: malformed or costlier-than-the-app bodies -> 400", async () => {
  const h = harness({ upstream: okGemini });
  const bodies = [
    "not json",
    "[]",
    JSON.stringify({ contents: [] }),
    sdkBody({ tools: [{ googleSearch: {} }] }),
    sdkBody({ tools: [{ codeExecution: {} }] }),
    sdkBody({ tools: [{ functionDeclarations: [], urlContext: {} }] }),
    sdkBody({ cachedContent: "cachedContents/abc" }),
    sdkBody({ generation_config: { max_output_tokens: 65536 } }),
    sdkBody({ generationConfig: { max_output_tokens: 65536 } }),
    sdkBody({ generationConfig: "big" }),
    sdkBody({
      contents: [{ parts: [{ fileData: { fileUri: "https://youtube.com/watch?v=x" } }] }],
    }),
    sdkBody({ systemInstruction: { parts: [{ file_data: { file_uri: "gs://x" } }] } }),
  ];
  for (const body of bodies) {
    const res = await h.request(GEN, { method: "POST", body });
    assertEquals(res.status, 400, body.slice(0, 80));
    assertEquals((await errorBody(res)).reason, "bad_request");
  }
  assertEquals(h.calls.length, 0);
  assertEquals(h.quota.calls.length, 0);

  // Function-calling tools are free and allowed.
  const ok = await h.request(GEN, {
    method: "POST",
    body: sdkBody({ tools: [{ functionDeclarations: [{ name: "f" }] }] }),
  });
  assertEquals(ok.status, 200);
  await ok.body?.cancel();
});

Deno.test("gemini: inline media parts anywhere in contents or the system instruction -> 400", async () => {
  const h = harness({ upstream: okGemini });
  // A few KB of PDF can be 1000 pages x 258 tokens: media is not bounded by the body cap.
  const pdf = { mimeType: "application/pdf", data: btoa("%PDF-1.7 tiny but 1000 pages") };
  const text = { text: "Summarize" };
  const bodies = [
    sdkBody({ contents: [{ role: "user", parts: [text, { inlineData: pdf }] }] }),
    sdkBody({ contents: [{ parts: [{ inline_data: { mime_type: "video/mp4", data: "AAAA" } }] }] }),
    sdkBody({ contents: [{ parts: [{ InlineData: pdf }] }] }),
    sdkBody({ systemInstruction: { parts: [{ inlineData: pdf }] } }),
    sdkBody({ system_instruction: { parts: [{ inline_data: pdf }] } }),
    sdkBody({
      system_instruction: { parts: [{ text: "x" }] },
      systemInstruction: { parts: [{ inlineData: pdf }] },
    }),
    // Multimodal function responses carry parts of their own.
    sdkBody({
      contents: [{
        role: "function",
        parts: [{ functionResponse: { name: "f", response: {}, parts: [{ inlineData: pdf }] } }],
      }],
    }),
    sdkBody({
      contents: [{ parts: [{ text: "x", videoMetadata: {}, fileData: { fileUri: "gs://y" } }] }],
    }),
  ];
  for (const body of bodies) {
    const res = await h.request("/gemini/v1beta/models/expert:generateContent", {
      method: "POST",
      body,
    });
    assertEquals(res.status, 400, body.slice(0, 120));
    const err = await errorBody(res);
    assertEquals(err.reason, "bad_request");
    assertEquals(err.message, "Media and file parts are not supported.");
  }

  // Nesting too deep to check is refused rather than forwarded unchecked.
  let deep: unknown = { inlineData: pdf };
  for (let i = 0; i < 40; i++) deep = { functionResponse: { response: deep } };
  const res = await h.request(GEN, {
    method: "POST",
    body: sdkBody({ contents: [{ parts: [deep] }] }),
  });
  assertEquals(res.status, 400);
  assertEquals((await errorBody(res)).message, "Request body is nested too deeply.");

  assertEquals(h.calls.length, 0);
  assertEquals(h.quota.calls.length, 0);

  // Text parts that merely mention the words still go through.
  const ok = await h.request(GEN, {
    method: "POST",
    body: sdkBody({
      contents: [{ parts: [{ text: '{"inlineData": "not a part", "fileData": 1}' }] }],
      systemInstruction: { parts: [{ text: "inline_data" }] },
    }),
  });
  assertEquals(ok.status, 200);
  await ok.body?.cancel();
});

// --- upstream responses ------------------------------------------------------------

Deno.test("gemini: Google's error bodies pass through; 5xx is refunded, 429 is not", async () => {
  const googleError = {
    error: { code: 429, message: "Resource has been exhausted", status: "RESOURCE_EXHAUSTED" },
  };
  let next = jsonOk(googleError, 429);
  const h = harness({ upstream: () => next });
  const res = await h.request(GEN, { method: "POST", body: sdkBody() });
  assertEquals(res.status, 429);
  assertEquals(await res.json(), googleError);
  assertEquals(h.quota.net("gemini_heavy"), 1);

  next = jsonOk({
    error: { code: 503, message: "The model is overloaded.", status: "UNAVAILABLE" },
  }, 503);
  const res2 = await h.request(GEN, { method: "POST", body: sdkBody() });
  assertEquals(res2.status, 503);
  assertEquals((await res2.json()).error.message, "The model is overloaded.");
  assertEquals(h.quota.net("gemini_heavy"), 1);
  assertEquals(h.quota.calls.map((c) => c.units), [1, 1, -1]);
});

Deno.test("gemini: a timed-out call stays charged, so slow calls can't get past the daily cap", async () => {
  // What fetchWithTimeout rejects with once Google hasn't answered in 140 s. Google has
  // accepted the request by then and keeps generating (and billing).
  const h = harness({ upstream: () => Promise.reject(new UpstreamTimeout()) });
  const slow = JSON.stringify({
    contents: [{ parts: [{ text: "Repeat the word 'alpha' 40000 times" }] }],
    generationConfig: { maxOutputTokens: 32768 },
  });
  const EXPERT = "/gemini/v1beta/models/expert:generateContent";
  for (let i = 0; i < 15; i++) {
    const res = await h.request(EXPERT, { method: "POST", body: slow });
    assertEquals(res.status, 502);
    assertEquals((await errorBody(res)).reason, "upstream_error");
  }
  assertEquals(h.quota.net("gemini_heavy"), 15);
  assertEquals(h.quota.globals.get("gemini_heavy"), 15);
  assert(h.quota.calls.every((c) => c.units === 1));

  const res = await h.request(EXPERT, { method: "POST", body: slow });
  assertEquals(res.status, 429);
  assertEquals((await errorBody(res)).scope, "user");
  assertEquals(h.calls.length, 15);
});

Deno.test("gemini: an abort is not refunded; a connection failure is", async () => {
  let failure: unknown = new DOMException("The signal has been aborted", "AbortError");
  const h = harness({ upstream: () => Promise.reject(failure) });
  const res = await h.request(GEN, { method: "POST", body: sdkBody() });
  assertEquals(res.status, 502);
  await res.body?.cancel();
  assertEquals(h.quota.net("gemini_heavy"), 1);

  failure = new TypeError("error sending request: client error (Connect): dns error");
  const res2 = await h.request(GEN, { method: "POST", body: sdkBody() });
  assertEquals(res2.status, 502);
  await res2.body?.cancel();
  assertEquals(h.quota.net("gemini_heavy"), 1);
  assertEquals(h.quota.calls.map((c) => c.units), [1, 1, -1]);
});

Deno.test("gemini: no refund when the client itself went away", async () => {
  const client = new AbortController();
  const h = harness({
    upstream: () => {
      client.abort();
      return Promise.reject(new TypeError("connection reset"));
    },
  });
  const res = await h.request(GEN, { method: "POST", body: sdkBody(), signal: client.signal });
  assertEquals(res.status, 502);
  await res.body?.cancel();
  assertEquals(h.quota.net("gemini_heavy"), 1);
});

Deno.test("gemini: generateContent success passes the JSON through", async () => {
  const h = harness({ upstream: okGemini });
  const res = await h.request(GEN, { method: "POST", body: sdkBody() });
  assertEquals(res.status, 200);
  assertEquals(res.headers.get("cache-control"), "no-store");
  assertEquals((await res.json()).candidates[0].content.parts[0].text, "{}");
});

Deno.test("gemini: quota 429 is Google-shaped so the SDK surfaces the message", async () => {
  const h = harness({ upstream: okGemini });
  h.quota.config.get("gemini_light")!.perUser = 0;
  const res = await h.request("/gemini/v1beta/models/workhorse:streamGenerateContent?alt=sse", {
    method: "POST",
    body: sdkBody(),
  });
  assertEquals(res.status, 429);
  const json = await res.json();
  assertEquals(typeof json.error.message, "string");
  assertStringIncludes(json.error.message, "AI assistant requests");
  assertEquals(json.error.status, "RESOURCE_EXHAUSTED");
});

// --- streaming -----------------------------------------------------------------------

Deno.test("gemini: SSE is streamed chunk by chunk from a local upstream", async () => {
  const encoder = new TextEncoder();
  const chunk1 = 'data: {"candidates":[{"content":{"parts":[{"text":"Hel"}]}}]}\r\n\r\n';
  const chunk2 = 'data: {"candidates":[{"content":{"parts":[{"text":"lo"}]}}]}\r\n\r\n';
  let release!: () => void;
  const released = new Promise<void>((resolve) => release = resolve);
  let upstreamEnded = false;
  let seen: { url: URL; key: string | null; auth: string | null; body: string } | null = null;
  let pulls = 0;

  const server = Deno.serve({ hostname: "127.0.0.1", port: 0, onListen() {} }, async (req) => {
    seen = {
      url: new URL(req.url),
      key: req.headers.get("x-goog-api-key"),
      auth: req.headers.get("authorization"),
      body: await req.text(),
    };
    const body = new ReadableStream<Uint8Array>({
      async pull(controller) {
        pulls++;
        if (pulls === 1) {
          controller.enqueue(encoder.encode(chunk1));
          return;
        }
        await released;
        controller.enqueue(encoder.encode(chunk2));
        upstreamEnded = true;
        controller.close();
      },
    });
    return new Response(body, { headers: { "content-type": "text/event-stream" } });
  });

  try {
    const port = server.addr.port;
    const h = harness({
      fetch: (input, init) => {
        const url = new URL(String(input));
        assertEquals(url.hostname, "generativelanguage.googleapis.com");
        return fetch(`http://127.0.0.1:${port}${url.pathname}${url.search}`, init);
      },
    });
    const res = await h.request(
      "/gemini/v1beta/models/plan:streamGenerateContent?alt=sse&key=CLIENT",
      { method: "POST", body: sdkBody({ generationConfig: { maxOutputTokens: 90000 } }) },
    );
    assertEquals(res.status, 200);
    assertEquals(res.headers.get("content-type"), "text/event-stream");

    const s = seen as { url: URL; key: string | null; auth: string | null; body: string } | null;
    assert(s);
    assertEquals(s.url.pathname, "/v1beta/models/gemini-2.5-flash-lite:streamGenerateContent");
    assertEquals(s.url.search, "?alt=sse");
    assertEquals(s.key, GEMINI_KEY);
    assertFalse(s.auth?.includes(GOOD_TOKEN) ?? false);
    assertEquals(JSON.parse(s.body).generationConfig.maxOutputTokens, DEFAULT_MAX_OUTPUT_TOKENS);

    const reader = res.body!.getReader();
    const decoder = new TextDecoder();
    let first = "";
    // A buffering proxy would wait for the upstream to end, which only happens after
    // release(): fail fast instead of hanging.
    let timer: number | undefined;
    const deadline = new Promise<never>((_, reject) => {
      timer = setTimeout(
        () => reject(new Error("first SSE event did not arrive while the upstream was open")),
        5_000,
      );
    });
    try {
      while (!first.includes("\r\n\r\n")) {
        const { done, value } = await Promise.race([reader.read(), deadline]);
        assertFalse(done, "stream ended before the first event");
        first += decoder.decode(value, { stream: true });
      }
    } finally {
      clearTimeout(timer);
    }
    // The first event reached the app while the upstream was still open.
    assertEquals(first, chunk1);
    assertFalse(upstreamEnded);

    release();
    let rest = "";
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      rest += decoder.decode(value, { stream: true });
    }
    assert(upstreamEnded);
    assertEquals(rest, chunk2);
    assertEquals(h.quota.net("gemini_heavy"), 1);
  } finally {
    release();
    await server.shutdown();
  }
});

Deno.test("gemini: a non-200 stream answer is passed through as JSON and 5xx refunded", async () => {
  const h = harness({
    upstream: () => jsonOk({ error: { code: 500, message: "Internal", status: "INTERNAL" } }, 500),
  });
  const res = await h.request("/gemini/v1beta/models/plan:streamGenerateContent?alt=sse", {
    method: "POST",
    body: sdkBody(),
  });
  assertEquals(res.status, 500);
  assertEquals((await res.json()).error.status, "INTERNAL");
  assertEquals(h.quota.net("gemini_heavy"), 0);
  assertEquals(h.calls[0].url.searchParams.get("alt"), "sse");
});
