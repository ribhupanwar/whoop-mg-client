# STRAP AI CORE V2 — optional hybrid advisory review

Extends PR #472. Local learning continues unchanged. No automatic provider calls,
fallback, cloud training, firmware actions or external model promotion.

Providers: OpenAI Chat Completions, Anthropic Messages, Gemini generateContent,
Groq, Ollama and custom OpenAI-compatible HTTPS chat-completions endpoint.
Model ID editable; suggested models are examples, not guaranteed available.
Groq/Gemini use existing Coach Keychain entries (removal affects Coach too).
Other keys are isolated, custom credentials scoped to exact endpoint; no key in
UserDefaults or body. HTTPS only, platform TLS validation, no redirects, no
cookies or persistent URL cache, 60-second bound and 1 MiB response limit.
Ollama requires a reachable trusted TLS reverse proxy (not a bare LAN HTTP
server); use a private network and authentication rather than exposing Ollama.

Settings > STRAP AI CORE > Optional AI provider & advisory review. Default
Local Only. Test connection sends a generic prompt only. Review sends generic
research question; optional per-screen toggle allows only aggregate counts and
boundary error summaries. Every outbound request requires confirmation.
External output is unverified text, never training input or executed code.
No provider account or key supplied; live API integration not tested.
Six synthetic request/response policy tests, pending full iOS CI.
