import Foundation

// Copied from a live docker/model-runner:latest server (v1.2.11) under Apple
// container 1.7.1 on 2026-12-02, model ai/smollm2:135M-Q4_0.
enum ModelRunnerFixtures {
    /// `GET /models` with one model.
    static let models = #"""
[{"id":"sha256:f7e2fcce3b781f7d3e7aa6d29b1d9aaaa9abaab9e819ca2c8c36dd915944f7cd","tags":["docker.io/ai/smollm2:135M-Q4_0"],"created":1745572126,"config":{"format":"gguf","quantization":"Q4_0","parameters":"134.52 M","architecture":"llama","size":"85.77 MiB"}}]
"""#
    /// `POST /models/create` with `Accept: application/json`.
    static let pullJSON = #"""
{"type":"progress","message":"Downloaded: 0.01 MB","total":91739856,"layer":{"id":"sha256:609e2cb599f84aaa41d8ef29d8fdb04d164fab22e8d9292ca34a599d0f56a338","size":12624,"current":12624},"mode":"pull"}
{"type":"progress","message":"Downloaded: 0.03 MB","total":91739856,"layer":{"id":"sha256:384a89bd054c0cc1b128d1adb2c6648867e5a84d166bc455c8bda6e4576c2779","size":91727232,"current":26847},"mode":"pull"}
{"type":"progress","message":"Downloaded: 0.01 MB","total":91739856,"layer":{"id":"sha256:609e2cb599f84aaa41d8ef29d8fdb04d164fab22e8d9292ca34a599d0f56a338","size":12624,"current":12624},"mode":"pull"}
{"type":"progress","message":"Downloaded: 0.03 MB","total":91739856,"layer":{"id":"sha256:384a89bd054c0cc1b128d1adb2c6648867e5a84d166bc455c8bda6e4576c2779","size":91727232,"current":35039},"mode":"pull"}
{"type":"progress","message":"Downloaded: 18.64 MB","total":91739856,"layer":{"id":"sha256:384a89bd054c0cc1b128d1adb2c6648867e5a84d166bc455c8bda6e4576c2779","size":91727232,"current":19544635},"mode":"pull"}
{"type":"progress","message":"Downloaded: 38.15 MB","total":91739856,"layer":{"id":"sha256:384a89bd054c0cc1b128d1adb2c6648867e5a84d166bc455c8bda6e4576c2779","size":91727232,"current":40005395},"mode":"pull"}
{"type":"progress","message":"Downloaded: 56.37 MB","total":91739856,"layer":{"id":"sha256:384a89bd054c0cc1b128d1adb2c6648867e5a84d166bc455c8bda6e4576c2779","size":91727232,"current":59111667},"mode":"pull"}
{"type":"progress","message":"Downloaded: 77.02 MB","total":91739856,"layer":{"id":"sha256:384a89bd054c0cc1b128d1adb2c6648867e5a84d166bc455c8bda6e4576c2779","size":91727232,"current":80762075},"mode":"pull"}
{"type":"progress","message":"Downloaded: 87.48 MB","total":91739856,"layer":{"id":"sha256:384a89bd054c0cc1b128d1adb2c6648867e5a84d166bc455c8bda6e4576c2779","size":91727232,"current":91727232},"mode":"pull"}
{"type":"success","message":"Model pulled successfully","total":0,"layer":{"size":0,"current":0},"mode":"pull"}
"""#
    /// `POST /models/create` without `Accept`: DMR escapes the lines as HTML.
    static let pullEscaped = #"""
{&#34;type&#34;:&#34;progress&#34;,&#34;message&#34;:&#34;Downloaded: 0.01 MB&#34;,&#34;total&#34;:91739856,&#34;layer&#34;:{&#34;id&#34;:&#34;sha256:609e2cb599f84aaa41d8ef29d8fdb04d164fab22e8d9292ca34a599d0f56a338&#34;,&#34;size&#34;:12624,&#34;current&#34;:12624},&#34;mode&#34;:&#34;pull&#34;}
{&#34;type&#34;:&#34;progress&#34;,&#34;message&#34;:&#34;Downloaded: 0.01 MB&#34;,&#34;total&#34;:91739856,&#34;layer&#34;:{&#34;id&#34;:&#34;sha256:609e2cb599f84aaa41d8ef29d8fdb04d164fab22e8d9292ca34a599d0f56a338&#34;,&#34;size&#34;:12624,&#34;current&#34;:12624},&#34;mode&#34;:&#34;pull&#34;}
{&#34;type&#34;:&#34;progress&#34;,&#34;message&#34;:&#34;Downloaded: 0.02 MB&#34;,&#34;total&#34;:91739856,&#34;layer&#34;:{&#34;id&#34;:&#34;sha256:384a89bd054c0cc1b128d1adb2c6648867e5a84d166bc455c8bda6e4576c2779&#34;,&#34;size&#34;:91727232,&#34;current&#34;:16878},&#34;mode&#34;:&#34;pull&#34;}
{&#34;type&#34;:&#34;progress&#34;,&#34;message&#34;:&#34;Downloaded: 0.02 MB&#34;,&#34;total&#34;:91739856,&#34;layer&#34;:{&#34;id&#34;:&#34;sha256:384a89bd054c0cc1b128d1adb2c6648867e5a84d166bc455c8bda6e4576c2779&#34;,&#34;size&#34;:91727232,&#34;current&#34;:25070},&#34;mode&#34;:&#34;pull&#34;}
{&#34;type&#34;:&#34;progress&#34;,&#34;message&#34;:&#34;Downloaded: 3.12 MB&#34;,&#34;total&#34;:91739856,&#34;layer&#34;:{&#34;id&#34;:&#34;sha256:384a89bd054c0cc1b128d1adb2c6648867e5a84d166bc455c8bda6e4576c2779&#34;,&#34;size&#34;:91727232,&#34;current&#34;:3267236},&#34;mode&#34;:&#34;pull&#34;}
{&#34;type&#34;:&#34;progress&#34;,&#34;message&#34;:&#34;Downloaded: 19.46 MB&#34;,&#34;total&#34;:91739856,&#34;layer&#34;:{&#34;id&#34;:&#34;sha256:384a89bd054c0cc1b128d1adb2c6648867e5a84d166bc455c8bda6e4576c2779&#34;,&#34;size&#34;:91727232,&#34;current&#34;:20408513},&#34;mode&#34;:&#34;pull&#34;}
{&#34;type&#34;:&#34;progress&#34;,&#34;message&#34;:&#34;Downloaded: 38.77 MB&#34;,&#34;total&#34;:91739856,&#34;layer&#34;:{&#34;id&#34;:&#34;sha256:384a89bd054c0cc1b128d1adb2c6648867e5a84d166bc455c8bda6e4576c2779&#34;,&#34;size&#34;:91727232,&#34;current&#34;:40656805},&#34;mode&#34;:&#34;pull&#34;}
{&#34;type&#34;:&#34;progress&#34;,&#34;message&#34;:&#34;Downloaded: 59.88 MB&#34;,&#34;total&#34;:91739856,&#34;layer&#34;:{&#34;id&#34;:&#34;sha256:384a89bd054c0cc1b128d1adb2c6648867e5a84d166bc455c8bda6e4576c2779&#34;,&#34;size&#34;:91727232,&#34;current&#34;:62783729},&#34;mode&#34;:&#34;pull&#34;}
{&#34;type&#34;:&#34;progress&#34;,&#34;message&#34;:&#34;Downloaded: 76.48 MB&#34;,&#34;total&#34;:91739856,&#34;layer&#34;:{&#34;id&#34;:&#34;sha256:384a89bd054c0cc1b128d1adb2c6648867e5a84d166bc455c8bda6e4576c2779&#34;,&#34;size&#34;:91727232,&#34;current&#34;:80193729},&#34;mode&#34;:&#34;pull&#34;}
{&#34;type&#34;:&#34;progress&#34;,&#34;message&#34;:&#34;Downloaded: 87.48 MB&#34;,&#34;total&#34;:91739856,&#34;layer&#34;:{&#34;id&#34;:&#34;sha256:384a89bd054c0cc1b128d1adb2c6648867e5a84d166bc455c8bda6e4576c2779&#34;,&#34;size&#34;:91727232,&#34;current&#34;:91727232},&#34;mode&#34;:&#34;pull&#34;}
{&#34;type&#34;:&#34;success&#34;,&#34;message&#34;:&#34;Model pulled successfully&#34;,&#34;total&#34;:0,&#34;layer&#34;:{&#34;size&#34;:0,&#34;current&#34;:0},&#34;mode&#34;:&#34;pull&#34;}
"""#
    /// A pull of a model that is already there.
    static let pullCached = #"""
{"type":"success","message":"Using cached model: 85.77 MiB","total":0,"layer":{"size":0,"current":0},"mode":"pull"}
"""#
    /// HTTP 500 body of a pull of a repository that does not exist.
    static let pullNotFound = #"""
error while pulling model: reading model from registry: failed to pull model "ai/does-not-exist-g31:latest": UNKNOWN - resolving docker.io/ai/does-not-exist-g31:latest: pull access denied, repository does not exist or may require authorization: server message: insufficient_scope: authorization failed
"""#
    /// `DELETE /models/ai/smollm2:135M-Q4_0?force=false`, HTTP 200.
    static let delete = #"""
[{"Untagged":"docker.io/ai/smollm2:135M-Q4_0"},{"Deleted":"sha256:f7e2fcce3b781f7d3e7aa6d29b1d9aaaa9abaab9e819ca2c8c36dd915944f7cd"}]
"""#
    /// HTTP 404 body of a delete.
    static let deleteNotFound = #"""
error while deleting model: model not found
"""#
    /// `POST /engines/v1/chat/completions`, `max_tokens` 32.
    static let chat = #"""
{"choices":[{"finish_reason":"stop","index":0,"message":{"role":"assistant","content":"Hello, welcome to Hugging Face!"}}],"created":1796252043,"model":"/models/bundles/sha256/f7e2fcce3b781f7d3e7aa6d29b1d9aaaa9abaab9e819ca2c8c36dd915944f7cd/model/model.gguf","system_fingerprint":"b12359-b1b770d90","object":"chat.completion","usage":{"completion_tokens":9,"prompt_tokens":36,"total_tokens":45,"prompt_tokens_details":{"cached_tokens":0}},"id":"chatcmpl-gpMK3kLWhSgT49HQ0dPTqqtezTTVu4ru","timings":{"cache_n":0,"prompt_n":36,"prompt_ms":40.176,"prompt_per_token_ms":1.116,"prompt_per_second":896.0573476702508,"predicted_n":9,"predicted_ms":24.758,"predicted_per_token_ms":3.09475,"predicted_per_second":323.12787785766216}}
"""#
}
