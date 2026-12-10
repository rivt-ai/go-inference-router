# go-inference-router

[![Release](https://img.shields.io/github/v/release/rivt-ai/go-inference-router?include_prereleases&sort=semver)](https://github.com/rivt-ai/go-inference-router/releases/latest)
[![Test](https://github.com/rivt-ai/go-inference-router/actions/workflows/test.yml/badge.svg)](https://github.com/rivt-ai/go-inference-router/actions/workflows/test.yml)
[![Lint](https://github.com/rivt-ai/go-inference-router/actions/workflows/lint.yml/badge.svg)](https://github.com/rivt-ai/go-inference-router/actions/workflows/lint.yml)
[![E2E](https://github.com/rivt-ai/go-inference-router/actions/workflows/e2e.yml/badge.svg)](https://github.com/rivt-ai/go-inference-router/actions/workflows/e2e.yml)

One model contract for Go agents, and a runtime that routes it to any provider.

Your host application asks for a **Model Profile** — a friendly ID like `sonnet`
or `local-coder` that a user configured in YAML. go-inference-router resolves
that profile and dispatches the call to the built-in OpenAI-compatible adapter
or to an isolated Provider Process. Your code never learns which provider
answered.

```text
host application (any Go agent, CLI, editor, service)
  └─ Go import, or llm.v1 JSON-RPC over stdio
       └─ go-inference-router
            ├─ OpenAI-compatible (built in, no extra dependencies)
            ├─ go-inference-router-provider-openai
            ├─ go-inference-router-provider-anthropic
            ├─ go-inference-router-provider-bedrock
            └─ your own Provider Process
```

Nothing here is host-specific: the host-facing
surface is a plain Go interface or a JSON-RPC protocol over stdio, so any agent
— Go or otherwise — can drive it.

## What you actually depend on

The repo is several Go modules, and **you only pay for the one you import**.
Nothing is pulled in transitively by importing the contract.

| You import | Modules in `go.mod` | You get |
|---|---:|---|
| `go-inference-router` | **0** | The contract types, plus the built-in OpenAI-compatible adapter |
| `.../router` | ~78 | Config files, secrets, provider processes, downloading and verifying providers |
| `.../provider/openaisdk` | 6 | OpenAI Responses API driver |
| `.../provider/anthropicsdk` | 13 | Anthropic Messages API driver |
| `.../provider/bedrocksdk` | 17 | Bedrock Converse driver |

That middle row is a module count, not a linking cost, and the two are nowhere
near each other. What a module requires and what the linker puts in your binary
are different questions — most of `router`'s ~78 modules serve code paths you
have to opt in to. Measured, on Linux/amd64:

| A binary that… | Size | Linked packages |
|---|---:|---:|
| calls a model through `openaicompat` | 5.4 MB | 192 |
| embeds the whole router (`router.Open`) | 5.7 MB | 200 |
| …and opts in to keyless verification | 27.4 MB | 555 |

**If you just want to call a model**, import the root module. It has zero
dependencies, and `provider/openaicompat` lives inside it — so talking to
OpenAI, llama.cpp, vLLM, Ollama, OpenRouter or LM Studio costs you nothing but
the standard library. This is the common case, and it is deliberately the
cheapest one.

**Embedding the whole router costs about 350 KB** over that: config, secrets,
provider process management, and verified provider installation. YAML parsing
(`configfile`) and the keychain-backed secret store (`secret`) are separate
packages you import only if you want them, which is why the number is small.

**Keyless verification is the one expensive thing, and it is opt-in.** Importing
`router/verify/sigstore` adds ~21 MB, because verifying a Rekor inclusion proof
drags in the transparency log's wire schema — gRPC, protobuf and OpenAPI
generated types — even though verification itself is offline and makes no
network call. Leave it out and you keep the Ed25519 trust root at no cost; see
[Getting a provider binary](#getting-a-provider-binary).

**The SDK-backed providers are separate modules** so their vendor SDKs never
reach anything that does not use them. Each ships as its own
`go-inference-router-provider-*` binary — a separate process, so importing
nothing and running all three costs your own binary nothing at all.

## Install

As a library:

```text
go get github.com/rivt-ai/go-inference-router          # the contract + built-in adapter
```

As a command, from a signed release:

```sh
gh release download --repo rivt-ai/go-inference-router -p 'go-inference-router-linux-amd64'
gh attestation verify go-inference-router-linux-amd64 --repo rivt-ai/go-inference-router
install -m 755 go-inference-router-linux-amd64 ~/.local/bin/go-inference-router
```

Not `go install`. Release builds embed the registry public key through the
linker, and `go install` cannot pass it, so a binary built that way has no trust
root: managed provider installation switches off and unsigned
`go-inference-router-provider-*` binaries on `PATH` become executable instead.
Build from source for development, where that is what you want; use a release
binary anywhere the verification described below is supposed to hold.

The root package is named `inference`. Examples in this repo import it as
`inference` or alias it to `router`; either reads fine.

## Quickstart

Talk to anything speaking the OpenAI chat-completions wire format — OpenAI,
llama.cpp, vLLM, Ollama, OpenRouter — with no routing and no config file:

```go
import (
    inference "github.com/rivt-ai/go-inference-router"
    "github.com/rivt-ai/go-inference-router/provider/openaicompat"
)

client := openaicompat.New(openaicompat.Config{
    Name:    "local",
    BaseURL: "http://localhost:8080/v1",
})

resp, err := client.ChatStream(ctx, inference.Request{
    Model:    "local-model",
    Messages: []inference.Message{inference.UserMessage("Say hello.")},
}, func(event inference.Event) error {
    if event.Kind == inference.EventContent {
        fmt.Print(event.Text)
    }
    return nil
})
```

`ChatStream` returns the same `*inference.Response` that `Chat` would have, so
streaming and non-streaming callers read the result identically.

Every failure is an `*inference.Error` with a stable `Kind`. Branch on
`inference.IsKind(err, inference.KindAuth)` and `inference.Retryable(err)`
rather than matching error text.

## Which integration mode do I want?

| You want | Use | Cost |
|---|---|---|
| One endpoint, no user configuration | the contract + `openaicompat` | no third-party dependencies |
| User-configured profiles inside your process | embed the `router` module | YAML, secrets, process management |
| Isolation from Go and from vendor SDKs | launch the Router, speak `llm.v1` | one child process |
| Your own model source | implement `router.Source` or a Provider Process | your code only |

The [integration guide](docs/integration.md) walks through all four in order,
and ends with a checklist for a new host.

## Runnable examples

Each is one small, hermetic `main.go` — no network, no API key, no installed
provider binaries.

```text
go run ./examples/library-chat          # smallest useful call
go run ./examples/library-streaming     # streaming events
go run ./examples/tool-calling          # tools and tool results
go run ./examples/capability-probing    # ask before you send
go run ./examples/typed-errors          # Kind-based error handling
go run ./examples/custom-provider       # supply your own provider
cd examples/embedded-router && go run . # profiles resolved in-process
```

**More documentation:** [architecture](docs/architecture.md) ·
[integration guide](docs/integration.md) · [diagrams](docs/diagrams/) ·
[decision records](docs/adr/) · [glossary](CONTEXT.md)

## Model configuration

The Router loads the user file from the OS config directory
(`go-inference-router/models.yaml`), then replaces same-named definitions with
workspace `.go-inference-router/models.yaml` entries. `--config path` loads only
that file.

```yaml
version: 1
providers:
  openai:
    type: openai
    secrets:
      api_key: {env: OPENAI_API_KEY}

  anthropic:
    type: anthropic
    secrets:
      api_key: {keychain: anthropic-api-key}

  local:
    type: openai-compatible
    base_url: http://localhost:8080/v1

models:
  gpt:
    provider: openai
    model: gpt-5
  sonnet:
    provider: anthropic
    model: claude-sonnet
  local-coder:
    provider: local
    model: qwen-coder
```

Only the keys under `models` are selectable Model Profile IDs — `sonnet`, not
`claude-sonnet`. Provider model discovery is informational until a user assigns
a friendly profile ID. Provider-specific settings belong under `options`;
credential references belong under `secrets` and are scoped to the selected
Provider Process. See [`examples/models.yaml`](examples/models.yaml) for every
built-in provider form.

### Secrets

Plaintext YAML secrets are rejected. A secret reference must use exactly one of:

- `env`: environment variable
- `keychain`: OS keychain/keyring account under service `go-inference-router`
- `secret`: age-encrypted local store entry
- `file`: regular owner-only file

Manage encrypted entries without ever printing their values:

```text
printf %s "$TOKEN" | go-inference-router secret set anthropic-api-key
go-inference-router secret list
go-inference-router secret delete anthropic-api-key
```

The encrypted store key comes from `INFROUTER_SECRET_STORE_KEY` or the OS
keychain. On headless Linux systems with no keychain service, the Router creates
an owner-only `secrets.key` beside `secrets.age`. It will not create a new
fallback key for an existing encrypted store.

## Providers

| Provider | Process | Stream | Tools | Schema | Images | Embeddings |
|---|---|:---:|:---:|:---:|:---:|:---:|
| OpenAI-compatible | built in | ✅ | ✅ | ✅ | — | ✅ |
| OpenAI Responses | `go-inference-router-provider-openai` | ✅ | ✅ | ✅ | — | ✅ |
| Anthropic Messages | `go-inference-router-provider-anthropic` | ✅ | ✅ | ✅ | — | — |
| Amazon Bedrock Converse | `go-inference-router-provider-bedrock` | — | ✅ | ✅ | ✅ | — |

Capability gaps are explicit and queryable. Unsupported behavior returns
`KindInvalidRequest`; it is never silently downgraded.

## Typed decisions (System One)

Decision-capable backends such as llama.cpp can answer `choice`, `score`, and
`noul` questions through `POST /v1/systemone`. The built-in
`openai-compatible` adapter implements the optional `inference.Decider`
interface. A compatible endpoint still needs a decision model loaded.

Enable each model profile explicitly:

```yaml
providers:
  local:
    type: openai-compatible
    base_url: http://localhost:8080/v1
models:
  local-decider:
    provider: local
    model: laya
    decisions: true
```

Call `r.Decide(ctx, "local-decider", request)` with an
`inference.DecisionRequest`. The router supplies the profile's model;
a conflicting request model is rejected. Disabled profiles and unsupported
providers return `KindInvalidRequest` before executing a backend decision.
`Capabilities.Decisions` reports effective support for the selected profile.
Toggling `decisions` on reload takes effect immediately without restarting
the provider or cancelling its active calls.

### TypeSafe Jev

[Jev](https://docs.typesafe.ai/api) serves only `POST /v1/systemone`. Set
`decisions_only` so capabilities report decisions alone; chat, streaming,
and embeddings fail locally with `KindInvalidRequest`, and discovery is empty:

```yaml
providers:
  jev:
    type: openai-compatible
    base_url: https://api.typesafe.ai/v1
    options: {decisions_only: true}
    secrets:
      api_key: {env: TYPESAFE_API_KEY}
models:
  jev:
    provider: jev
    model: jev-latest
    decisions: true
```

Library users can skip the router:

```go
jev := openaicompat.New(openaicompat.JevConfig(os.Getenv("TYPESAFE_API_KEY")))
resp, err := jev.Decide(ctx, inference.DecisionRequest{Model: openaicompat.JevModel, ...})
```

Override `BaseURL` on the returned config for a self-hosted Jev-compatible
server.

For direct adapter calls, set `openaicompat.Config.DecisionModels` to the
allowed model IDs and include `DecisionRequest.Model`. See the
[runnable decision example](examples/decisions/main.go):

```sh
go run ./examples/decisions -url http://localhost:8080/v1 -model laya
```

This example calls a real backend; it requires a server version supporting
System One and a loaded decision model. Set `SYSTEMONE_API_KEY` if needed.
The existing chat E2E fixture predates System One and cannot validate this
endpoint; run the example against your pinned decision server/model as a
live smoke check.

Requests contain JSON `state` and a map of question IDs. Each question has
JSON `instructions` and exactly one typed variant: `ChoiceQuestion` with
option descriptions, `ScoreQuestion` with 2–10 ordered levels, or
`NoulQuestion` with optional true/false descriptions. State and instructions
accept JSON strings, objects, or arrays. Streaming and images are unsupported,
including recognized image blocks embedded in JSON state.

Results retain typed answers, probabilities, confidence, score legends, and
normalized token usage. Zero-valued scores and probabilities are valid.
Backend-specific model limits remain the backend's responsibility.
Malformed answers return `KindProtocol`; HTTP 404, 405, and 501 from this
endpoint return non-retryable `KindInvalidRequest` with the original status.

Process clients use `llm.v1.decide`; provider processes use
`llm.v1.provider.decide` and must advertise `decisions: true`.
The protocol uses the neutral Go contract, which the adapter translates into
System One's `type`/`criteria` wire format. For example:

```json
{
  "jsonrpc": "2.0",
  "id": 1,
  "method": "llm.v1.decide",
  "params": {
    "profile_id": "local-decider",
    "request": {
      "state": {"message": "I was charged twice."},
      "questions": {
        "billing": {
          "instructions": "Is this a billing issue?",
          "noul": {}
        }
      }
    }
  }
}
```

The result wraps `response`, containing `answers` and `usage`; the answer
above has the shape `{"billing":{"noul":{"noul":0.98}}}`. Existing cancellation,
process concurrency, and opt-in request observations also apply to decisions.
Older processes without the capability are rejected locally.

## The `llm.v1` process protocol

A host launches one Router child and speaks newline-delimited JSON-RPC 2.0 over
stdin/stdout; Provider Processes use the same transport. Calls are multiplexed
by request ID. A Provider Process advertises its maximum concurrency and the
Router queues work above that limit. Provider stdout is reserved for protocol
messages, stderr for logs.

`llm.v1` covers:

- initialization and version negotiation
- profile listing, provider status, discovery, metadata, and capabilities
- chat with ordered streaming events, tools, multimodal blocks, and JSON Schema
- embeddings, typed decisions, typed errors, cancellation, and graceful shutdown
- live configuration reload and explicit Provider Process stop
- opt-in typed lifecycle, request, install, and SDK retry observations
- signed install discovery, planning, approval, and exact-version removal

Reloading configuration keeps unchanged providers running. Changed or removed
Provider Definitions cancel their active calls and close their processes;
profile-only changes reuse the existing provider. Registry configuration still
requires a Router restart.

### Installing providers is never implicit

Missing first-party providers are never executed behind your back. The Router
returns an install plan, then waits for a separate approval call. It verifies an
Ed25519-signed registry, artifact size, and SHA-256 before an atomic install in
the user cache, records the digest, and verifies it again immediately before
execution.

Release builds embed the registry public key; private registries may set
`registry.url` and `registry.public_key` in YAML. When an installer is
configured, unmanaged `go-inference-router-provider-*` binaries found on `PATH`
are disabled unless `registry.allow_path_lookup: true` is set explicitly.

Manifest verification is a seam (`install.Verifier`), so the trust model is a
deployment choice. `router/verify/sigstore` verifies the manifest against a
Sigstore bundle instead — authenticating *who published it*, via the release
workflow's OIDC identity recorded in a public transparency log, rather than a
long-lived key someone has to hold and rotate. A host running its own registry
supplies its own verifier through `router.Options.RegistryVerifier`. See
[ADR 0007](docs/adr/0007-keyless-registry-verification.md).

### Getting a provider binary

Four ways, and they do not offer the same guarantees:

| How | Verification |
|---|---|
| Managed install (`llm.v1.install.plan` → `approve`, or `Installer().Plan` → `Approve`) | Signed manifest, size and SHA-256 on download, digest re-checked before every launch |
| `path:` on a Provider Definition | **None.** The file is executed as given |
| On `PATH`, with `registry.allow_path_lookup: true` | **None.** Found by name |
| `make build` into `.cache/bin` | **None.** Development only |

Only the first is verified. The other three exist because a host may have its
own supply chain, or none at all — but a config that sets `path:` has opted out
of everything this section describes, silently and per provider.

Managed installation needs a trust root, and a host embedding the router module
has no compiled-in key. Use the keyless policy for this repository's registry:

```go
verifier, err := sigstore.NewVerifier(sigstore.ReleasePolicy())
r, err := router.Open(ctx, router.Options{Config: &cfg, RegistryVerifier: verifier})

plan, err := r.Installer().Plan(ctx, "anthropic", "")   // "" selects newest stable
// show plan.Source, plan.Size, plan.SHA256 to whoever approves
path, err := r.Installer().Approve(ctx, plan.ID)
```

The two calls are deliberately separate: nothing is downloaded until something
approves the plan, and a plan is one-use and expires. See
[docs/integration.md](docs/integration.md) for the full flow.

Implicit installs and launches select the newest stable semantic version;
prereleases and legacy version identifiers require an exact version. Hosts can
query `llm.v1.install.available` without creating an approval plan, then reclaim
old cached versions with `llm.v1.install.remove`. Removal refuses versions
pinned by configuration and stops unpinned processes of the same type before
deleting their cache entry. Retention count is host policy.

## Development

```text
make test             # dependency-free core and compatible adapter
make test-submodules  # Router plus all SDK Provider Processes
make test-race
make build
make lint
make verify
make e2e              # pinned llama.cpp and real model
```

Build signed release assets with `make release VERSION=vX.Y.Z`. It requires
`INFROUTER_REGISTRY_PUBLIC_KEY`, `INFROUTER_REGISTRY_SIGNING_KEY`, and
optionally `INFROUTER_RELEASE_BASE_URL`.

`go.work` puts every module in one workspace, so local builds and tests use the
checkout. Published submodules still require the root module *by version* — a
dependency's `replace` directives are ignored by whoever imports it — so their
`go.mod` has to name the version being released.

### Releasing

Run the **Release** workflow from `main` with the version (`vX.Y.Z`). It opens
a `chore(release): vX.Y.Z` PR that points each submodule at that version and
records the root module's hash in its `go.sum` (`make prepare-release`), and
merges it once required checks pass. When it lands, the same workflow builds and signs
the assets, publishes the release, verifies each submodule with `GOWORK=off`
(as a consumer sees it) and creates the per-directory tags (`router/vX.Y.Z`)
the module proxy resolves them from - all on the merge commit.

The root hash can be recorded before the tag exists because the release commit
changes only submodule files, which the root module's zip excludes;
`scripts/modsum` computes it from git the way the proxy does.

## Status

Pre-1.0 and unreleased. The Go API may still change without notice. The
additive `llm.v1` process protocol is the compatibility commitment — pin to it
if you want stability today.
