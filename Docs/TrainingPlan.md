# Guided training plan

## Goal

Help someone make a small add-on for an existing text model with their own examples. Use short labels, one clear next action and optional details. Explain that a model can make mistakes and training can teach a pattern without making a reliable copy of every fact.

## Decisions

1. **Add your info.** Start with notes, readable documents, a specific exchange from Chat, or a hand-written pair. Keep named sets on this Mac. Include a separate path for existing MLX folders and the sample.
2. **Make drafts.** Use the current single-Mac text server or offer to start the chosen model. Send only user-selected text to the loopback service with no tools or chat history. Refuse a cluster. Give users a stop button, visible progress, and a way to keep partial work. Permit a different base model for training after the server stops.
3. **Review examples.** Show the source beside the question and answer. Let people correct, approve or discard each one. Never turn generated text into training material automatically. Keep drafts separate from the approved export.
4. **Train.** Explain how to stop a running server, especially when others use it. Show the target model, count and settings before starting. Validate the actual data with the selected tokenizer. Protect the original model, old adapters, unsent chat and local sources. Keep the technical controls, loss chart and sample under plain labels.
5. **Try it.** Let the user ask the original and trained model the same question. Keep the training set for edits. Allow a new round, an export, or removal.

## Verification gates

- Check storage, permissions, duplicates, empty examples, reviewed-only exports and round trips with temporary fixtures.
- Check model response parsing, cancellation, network isolation and truthful failure messages. Test with an installed small model.
- Run local MLX on a reviewed set. Confirm the saved adapter loads, the base stays available and unrelated chats do not change.
- Inspect native screens at normal and narrow widths. Run chat and server regression checks. Package one local ad-hoc update. No public upload.

These decisions use the [MLX LM training guide](https://github.com/ml-explore/mlx-lm/blob/main/mlx_lm/LORA.md) and [Apple’s writing guidance](https://developer.apple.com/design/human-interface-guidelines/writing).
