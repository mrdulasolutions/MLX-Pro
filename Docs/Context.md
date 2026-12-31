# Chat space

**Context** below the message box shows how much the selected model can read at once. That total includes earlier messages, the current question, documents, tool descriptions, formatting and the space set aside for the reply. Choose **Context** for details. **Last prompt** is the measured input at the start of the last model request. It excludes your unsent draft and any tool results added later in that reply.

LlamaIndex budgets native text chats with the loaded tokenizer. When you switch to a smaller model, older exchanges may no longer fit in the input. They remain in History and the PDF. Tools and chats with images, video or sound keep their own size checks.

Lower **Reply limit** to leave more room for the conversation. That control sets a ceiling on one answer. A model can finish earlier. If the input is too long, the app reports the counts and keeps the conversation. It does not silently drop earlier messages. Start a fresh chat or shorten your message or documents.

## Local checks

These are the automatic text settings for the models tested on an M4 Pro with 24 GB of unified memory. No extra position scaling was enabled. The sizes apply to these local conversions.

| Selected model | Total tokens | Text import limit without media | Local check |
| --- | ---: | ---: | --- |
| Qwen3 0.6B 4-bit | 32,768 | 384 KB | Recalled a name from the start of 32,531 input tokens |
| Gemma 4 E2B 4-bit | 131,072 | 384 KB | Recalled a name from the start of 65,030 input tokens |
| SmolVLM 256M 4-bit | 8,192 | 384 KB | Verified model switch, image and video chat |

The [Qwen3 model card](https://huggingface.co/Qwen/Qwen3-0.6B) lists 32,768 tokens. The original 40,960-position Qwen3 configuration gets this more conservative limit. [Gemma 4 E2B](https://ai.google.dev/gemma/docs/core/model_card_4) supports a 128K context. Its local text settings are inside `text_config`. The full 128K generation path has not been benchmarked here. The synthetic repetition tests check that long inputs run and an early word can survive. They do not measure document accuracy.

## How the estimate works

- The app previews the selected model. A loaded server reports its actual allowance. Choose the smaller valid declared length across the top-level and nested text configurations. Unknown metadata stays at 8,192 tokens or a lower known model limit.
- Keep room for the system using the smallest of physical memory minus 3 GiB, 80% of physical memory and [Metal's recommended working set](https://developer.apple.com/documentation/metal/mtldevice/recommendedmaxworkingsetsize). Use up to 85% of this budget for expansion. Subtract weights, the loaded adapter, a working allowance of at least 1 GiB or one eighth of weight size, and an extra 1.5 GiB for media encoders.
- Estimate half-precision keys and values using layers, key/value heads and head width. Allow for wider global heads and per-layer inputs. Round expansion to 1,024-token blocks. If the estimate suggests no expansion, retain the earlier 8,192-token ceiling or the model limit if smaller. This is a sizing estimate. Other apps and model-specific allocations affect available memory.
- Use 512-token prefill steps for long requests to reduce the transient memory used while reading a prompt. [MLX LM describes the speed and memory tradeoff](https://github.com/ml-explore/mlx-lm/blob/main/README.md). For conversations with images, video or audio, retain the 8,192-token ceiling because some media paths cannot use chunked prefill. The model processor counts the actual input before generation.
- Clusters negotiate the smallest per-worker allowance. Each worker budgets the complete weight size conservatively. Workers must run compatible builds. The local two-process test covers the ring transport. No physical Thunderbolt cluster was tested.
- Chat accepts up to 384 KB of extracted text for document chats and 24 KB alongside media. [Document search](Retrieval.md) selects text for the current question within a smaller budget. The final check uses the model tokenizer. HTTP requests from the private Mac Chat client have a 1 MiB limit. The public API keeps its 256 KiB, 256-message and 4,096-output-token limits and existing response format. Training examples use a separate 512-token budget.
