# Training quality in MLX Pro

## What went wrong

I reproduced the reported failure in the local MLX worker. In a six-prompt check the affected add-on repeated text on all six prompts. Its original model did so on none of them. The test used fresh prompts and the same greedy decoder on both sides. The failure was already present before SwiftUI rendered any text.

The run used two PDF-derived pairs, one of which had a single 39-character answer with 26 digits. It ran eight single-example updates at 0.0001 on four layers. There were no separate validation examples. These observations are warning signs. They do not identify one sole cause. The original PDF was not retained in the set, so it is impossible to tell from the saved pairs alone whether the string was a real ID or an extraction error.

## Evidence and decisions

- The [MLX LM training guide for our pinned version](https://github.com/ml-explore/mlx-lm/blob/v0.32.2/mlx_lm/LORA.md) describes LoRA for the original weights and QLoRA for quantized weights. It supports separate training, validation and test data and masking the prompt. Keep the chat template and tokenizer used at inference. Teach the final reply and its end marker.
- The [0.32.2 trainer](https://github.com/ml-explore/mlx-lm/blob/v0.32.2/mlx_lm/tuner/trainer.py) uses a shifted target and an inclusive end bound. A local five-token probe with an offset of three scored three targets after padding. Only two belong to the reply. Use the trainer's custom loss hook to exclude all positions at or beyond the unpadded length. Test token counts and invariance to the padding value.
- The [MLX LM defaults](https://github.com/ml-explore/mlx-lm/blob/v0.32.2/mlx_lm/lora.py) use a learning rate of 0.00001. The previous small-set preset was ten times higher. Use the library rate with four passes for up to 16 approved examples and two for larger sets, capped at 10,000 updates. The boundary is a product heuristic. These are starting values to test on each model. There is no universal safe number of examples or steps.
- [Supervised fine-tuning guidance](https://huggingface.co/docs/trl/en/sft_trainer) and [data quality and evaluation guidance](https://developers.openai.com/api/docs/guides/fine-tuning-best-practices) support using clean, consistent examples, separating evaluation data and comparing runs. Keep one-off codes and repeated fragments out of generated drafts. Allow held-out examples. Compare loss before and after on the same split and check unrelated behavior. A fluency check cannot certify correctness.
- [Retrieval research](https://arxiv.org/abs/2005.11401) and [contextual retrieval](https://www.anthropic.com/research/contextual-retrieval) support keeping source context available for specific facts. Show matching passages with page numbers from the files the user has loaded. This is a local text search. It cannot verify the legal meaning of a form or calculate a liability.
- [Qwen3’s model card](https://huggingface.co/Qwen/Qwen3-0.6B#best-practices) describes how decoding affects repetition. Keep both sides of the evaluation on the same deterministic decoder. Changing only the trained model's decoder could hide a regression. Leave the existing API contract alone.

## Two-model experiment

I ran `Tests/training_trials.py` on this Mac with Qwen3 0.6B and Gemma 4 E2B, both 4-bit. Each run used the same four training pairs about a fictional project, one separate validation question, four adapted layers and batch size one. The trainer selected the lowest measured validation loss. Two more paraphrases and three unrelated prompts were kept out of checkpoint selection. The controls covered addition, a familiar color and a capital city.

| Maximum steps | Learning rate | Qwen recall | Qwen controls | Gemma recall | Gemma controls |
| --- | --- | --- | --- | --- | --- |
| Original | — | 0/2 | 3/3 | 0/2 | 3/3 |
| 8 | 0.00001 | 0/2 | 3/3 | 2/2 | 3/3 |
| 16 | 0.00001 | 2/2 | 3/3 | 2/2 | 3/3 |
| 8 | 0.00005 | 2/2 | 3/3 | 2/2 | 3/3 |
| 16 | 0.00005 | 2/2 | 3/3 | Rejected | Rejected |
| 16 | 0.00010 | 2/2 | 2/3 | 2/2 | 1/3 |

The 16-step run at the library rate was the lowest rate that passed all five checks on both models at this step budget. The best checkpoint was step 16 for both. Qwen’s validation loss went from 1.90150 to 0.02779 and Gemma’s from 5.47948 to 0.00434. Gemma’s 16-step run at 0.00005 failed the empty or repeating reply check. At 0.00010, loss looked excellent even as unrelated answers got worse.

These are small, single-seed smoke tests. Each point means a response contained an expected string and ended naturally within 96 tokens. This can credit a response that also contains an error. The scores do not measure general knowledge or document accuracy. Repeat with new tasks, different seeds and human review before choosing a production preset. The app’s own pre-save probes only screen for empty or repeating answers. They do not grade factual accuracy.

To reproduce, use the installed MLX Python environment and run `python -IB Tests/training_trials.py` and `python -IB Tests/training_trials.py gemma-4-e2b-it-4bit` with those model folders already installed. The script uses temporary add-on folders.

## Release checks

Check damaged text, codes, legitimate amounts, page references, conflicting answers, held-out separation, padding, cancellation and rejection of repeating add-ons. Test the same prompt with both models. Use fresh questions and a separate task outside the training set. Keep training content, prompts and completions out of adapter metadata. Run synthetic probes in temporary folders. Leave earlier runs, chats and source files untouched.
