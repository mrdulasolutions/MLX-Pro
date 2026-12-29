"""Offline experiment only. Read the specific BGE small EN v1.5 F16 GGUF fixture.
Uses an existing gguf-py reader. No model code, network fetches or app dependency changes.
"""
from pathlib import Path
import sys

import mlx.core as mx
import mlx.nn as nn
import numpy as np
from tokenizers import Tokenizer, models, normalizers, pre_tokenizers


def encode(reader: Path, model: Path, passages, questions):
    sys.path.insert(0, str(reader.resolve()))
    from gguf import GGUFReader
    source = GGUFReader(str(model))
    def field(name):
        return source.get_field(name).contents()
    assert field("general.architecture") == "bert"
    assert field("bert.block_count") == 12 and field("bert.embedding_length") == 384
    assert field("bert.attention.head_count") == 12 and field("bert.pooling_type") == 2
    assert all(t.data.dtype in [np.float16, np.float32] for t in source.tensors)
    ws = {t.name: mx.array(t.data, dtype=mx.float32) for t in source.tensors}
    # Restore the WordPiece notation that this GGUF conversion replaces.
    tokens = field("tokenizer.ggml.tokens")
    vocab = {s[1:] if s.startswith("▁") else "##" + s: i for i, s in enumerate(tokens)}
    vocab["[UNK]"] = 100
    tokenizer = Tokenizer(models.WordPiece(vocab=vocab, unk_token="[UNK]"))
    tokenizer.normalizer = normalizers.BertNormalizer(lowercase=True)
    tokenizer.pre_tokenizer = pre_tokenizers.BertPreTokenizer()
    assert tokenizer.encode("The city of London").ids == [1996, 2103, 1997, 2414]

    def linear(x, name):
        return x @ ws[name + ".weight"].T + ws[name + ".bias"]

    def norm(x, name):
        return mx.fast.layer_norm(x, ws[name + ".weight"], ws[name + ".bias"], 1e-12)

    def batch(strings):
        ids = [[101, *tokenizer.encode(s).ids, 102] for s in strings]
        n = max(map(len, ids))
        assert n <= 512
        idx = mx.array([s + [0] * (n - len(s)) for s in ids])
        mask = (mx.arange(n) < mx.array(list(map(len, ids)))[:, None])[:, None, None, :]
        x = ws["token_embd.weight"][idx] + ws["position_embd.weight"][:n] + ws["token_types.weight"][0]
        x = norm(x, "token_embd_norm")
        for layer in range(12):
            prefix = f"blk.{layer}."
            q, k, v = (linear(x, prefix + "attn_" + a).reshape(len(ids), n, 12, 32).transpose(0, 2, 1, 3)
                       for a in "qkv")
            a = mx.fast.scaled_dot_product_attention(q, k, v, scale=32 ** -0.5, mask=mask)
            a = a.transpose(0, 2, 1, 3).reshape(x.shape)
            x = norm(x + linear(a, prefix + "attn_output"), prefix + "attn_output_norm")
            y = linear(nn.gelu(linear(x, prefix + "ffn_up")), prefix + "ffn_down")
            x = norm(x + y, prefix + "layer_output_norm")
        return np.asarray(x[:, 0])

    inputs = passages + ["Represent this sentence for searching relevant passages: " + q for q in questions]
    vectors = np.concatenate([batch(inputs[i:i+16]) for i in range(0, len(inputs), 16)])
    assert np.allclose(vectors[0], batch(inputs[:1])[0], rtol=0.001, atol=0.0001)
    return vectors
