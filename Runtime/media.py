"""One private, offline generation for native Chat. No HTTP, URLs or file paths in messages."""
import base64
import io
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from library import check_model, event
from context_window import context_for, over_limit


def respond(path, data):
    from PIL import Image
    import numpy as np
    from mlx_vlm import load
    from mlx_vlm.prompt_utils import get_message_json

    cfg = json.loads((path / "config.json").read_text())
    family = cfg.get("model_type")
    modes = json.loads(Path(__file__).with_name("media.json").read_text()).get(family)
    limit = data["limit"]
    if not modes or not 1 <= limit <= 4096 or not 1 <= len(data["messages"]) <= 256:
        raise ValueError("Unsupported model, reply limit or number of messages.")
    images, audio, messages = [], [], []
    for turn in data["messages"]:
        role, text = turn["role"], turn["content"]
        pictures, sounds = turn.get("images", []), turn.get("audio", [])
        if role not in ("user", "assistant") or (role != "user" and (pictures or sounds)):
            raise ValueError("Invalid attachment role.")
        for encoded in pictures:
            if "image" not in modes or not cfg.get("vision_config") or len(images) >= 8:
                raise ValueError("This chat cannot accept more images.")
            image = Image.open(io.BytesIO(base64.b64decode(encoded, validate=True)), formats=["JPEG"])
            if max(image.size) > 1024:
                raise ValueError("Image exceeds the local preview size.")
            images.append(image.convert("RGB"))
        for encoded in sounds:
            if "audio" not in modes or not cfg.get("audio_config") or audio:
                raise ValueError("Use one supported sound clip per conversation.")
            pcm = np.frombuffer(base64.b64decode(encoded, validate=True), dtype="<i2")
            if not 0 < len(pcm) <= 16000 * 30:
                raise ValueError("Use a sound clip of up to 30 seconds.")
            audio.append(pcm.astype(np.float32) / 32768)
        if "mlx_context" not in data:
            messages.append(get_message_json(family, text, role=role, num_images=len(pictures), num_audios=len(sounds)))

    model, processor = load(str(path), trust_remote_code=False)
    if "mlx_context" in data:
        if images or audio:
            raise ValueError("Use the media path for images and sound.")
        import local_chat
        def generate(turns):
            prepared = [get_message_json(family, m["content"], role=m["role"], num_images=0, num_audios=0)
                        for m in turns]
            return decode(model, processor, path, cfg, prepared, [], [], limit)
        result = local_chat.answer(data["messages"], data["mlx_context"], getattr(processor, "tokenizer", processor),
                                   context_for(path, cfg), limit, path.name, generate)
        return bool(str(result).strip())
    return bool(decode(model, processor, path, cfg, messages, images, audio, limit).strip())


def decode(model, processor, path, cfg, messages, images, audio, limit):
    from mlx_vlm import stream_generate
    from mlx_vlm.prompt_utils import get_chat_template
    from mlx_vlm.utils import prepare_inputs, should_add_special_tokens
    # The messages already contain per-turn media markers. Running a processor's
    # media-counting wrapper again can move prior audio to the last user turn.
    # Render the checkpoint template once, then let the processor encode tensors.
    tokenizer = getattr(processor, "tokenizer", processor)
    template = getattr(tokenizer, "chat_template", None) or getattr(processor, "chat_template", None)
    if not template:
        raise ValueError("The selected checkpoint needs a local chat template.")
    prompt = get_chat_template(tokenizer, messages, True, chat_template=template, enable_thinking=False)
    inputs = dict(prepare_inputs(
        processor, images=images or None, audio=audio or None, prompts=prompt,
        image_token_index=getattr(model.config, "image_token_index", None),
        add_special_tokens=should_add_special_tokens(model.config.model_type, processor)))
    if images and inputs.get("pixel_values") is None:
        raise ValueError("This model processor did not accept the images.")
    if audio and not any(k in inputs for k in ("input_features", "audio_features", "audio_values", "audio_mel")):
        raise ValueError("This processor did not accept audio. Choose a model with an audio encoder.")
    if "attention_mask" in inputs:
        inputs["mask"] = inputs.pop("attention_mask")
    context = context_for(path, cfg, attachments=bool(images or audio))
    event("context", context=context, prompt=inputs["input_ids"].size)
    if inputs["input_ids"].size + limit > context:
        raise ValueError(over_limit(inputs["input_ids"].size, limit, context))
    options = {"prefill_step_size": 512} if inputs["input_ids"].size > 8192 else {}
    result = None
    output = []
    for result in stream_generate(model, processor, prompt, max_tokens=limit, temperature=0,
                                  enable_thinking=False, **options, **inputs):
        if result.text:
            output.append(result.text)
            event("piece", text=result.text)
    if result is None:
        raise ValueError("No output from the model.")
    event("metrics", tokens=result.generation_tokens, rate=round(result.generation_tps, 1),
          memory=round(result.peak_memory, 2))
    event("complete", limited=result.generation_tokens >= limit)
    return "".join(output)


if __name__ == "__main__":
    try:
        from engine import watch_parent
        watch_parent()
        request = sys.stdin.buffer.read(16 * 1024 * 1024 + 1)
        if len(request) > 16 * 1024 * 1024:
            raise ValueError("Attachment limit reached. Start a new chat.")
        respond(check_model(sys.argv[1]), json.loads(request))
    except Exception as exc:
        event("error", text=f"Local media chat failed. {str(exc)[:220]}")
        sys.exit(1)
