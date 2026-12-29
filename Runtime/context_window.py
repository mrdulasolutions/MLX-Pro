"""Choose a context window without changing model positions or dropping history."""
from pathlib import Path

GIB = 1 << 30
FALLBACK = 8192
MAX_LENGTH = 1 << 24


def positive(value, maximum):
    return value if type(value) is int and 0 < value <= maximum else None


def model_limits(config):
    """Match ModelManifest for both ordinary and nested multimodal configs."""
    inner = config.get("text_config")
    text = inner if isinstance(inner, dict) and inner else config
    lengths = [n for source in (text, config)
               for key in ("max_position_embeddings", "n_positions", "max_seq_len")
               if (n := positive(source.get(key), MAX_LENGTH))]
    limit = min(lengths, default=FALLBACK)
    # Use the original Qwen3 model card's 32K native window for the 40960 config.
    if (text.get("model_type") or config.get("model_type")) in ("qwen3", "qwen3_moe") and limit == 40960:
        limit = 32768
    layers = positive(text.get("num_hidden_layers"), 1024)
    heads = positive(text.get("num_attention_heads"), 1024)
    kv = positive(text.get("num_key_value_heads", heads), 1024)
    width = positive(text.get("head_dim"), 4096)
    hidden = positive(text.get("hidden_size"), 65536)
    if width is None and heads and hidden and hidden % heads == 0:
        width = positive(hidden // heads, 4096)
    if not (layers and kv and width):
        return limit, None
    # Budget full-length KV even on sliding/shared layers. Account for larger
    # global heads and per-layer inputs on hybrid models such as Gemma 4.
    kinds = text.get("layer_types")
    global_layers = (kinds.count("full_attention") if isinstance(kinds, list)
                     and len(kinds) == layers else layers)
    global_width = max(width, positive(text.get("global_head_dim"), 4096) or width)
    global_kv = max(kv, positive(text.get("num_global_key_value_heads"), 1024) or kv)
    extra = positive(text.get("hidden_size_per_layer_input"), 65536) or 0
    cells = (layers - global_layers) * width * kv + global_layers * global_width * global_kv
    return limit, 4 * cells + 2 * layers * extra


def auto_context(config, weights, device, *, attachments=False):
    limit, cost = model_limits(config)
    physical = positive(device.get("memory_size"), 1 << 60)
    metal = positive(device.get("max_recommended_working_set_size"), 1 << 60)
    # Some media processors cannot use bounded chunked prefill with images.
    if attachments or not cost or not physical or not metal or weights <= 0:
        return min(limit, FALLBACK)
    budget = min(physical - 3 * GIB, physical // 5 * 4, metal)
    scratch = max(GIB, weights // 8)
    if config.get("vision_config") is not None or config.get("audio_config") is not None:
        scratch += 3 * GIB // 2
    space = budget * 85 // 100 - weights - scratch
    # Only expand beyond the prior allowance if there is estimated headroom.
    affordable = max(FALLBACK, space // cost // 1024 * 1024)
    return min(limit, affordable)


def context_for(path, config, *, attachments=False, adapter=None):
    import mlx.core as mx
    weights = sum(f.stat().st_size for f in Path(path).glob("*.safetensors"))
    if adapter:
        weights += (Path(adapter) / "adapters.safetensors").stat().st_size
    return auto_context(config, weights, mx.device_info(), attachments=attachments)


def over_limit(prompt, reply, context):
    return (f"This chat needs {prompt:,} tokens plus {reply:,} for the reply. "
            f"The limit is {context:,}. Shorten the message or files, lower the reply limit or start a new chat.")
