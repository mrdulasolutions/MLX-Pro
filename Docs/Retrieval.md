# Ask My Files in MLX Pro

Local retrieval study • December 27, 2026 • Prototype outside the app

## Decision

Add **Ask My Files** to Chat, with an optional **Project Files** shelf in each project. Keep the search engine independent of the chat model and its add-on. For a simple lookup, show the matching field and a link to the page even when no chat model is running. Use the model to explain the evidence when that helps. Leave Training for skills, tone and patterns.

For example, on the fictional documents in this study, “What’s the tax balance for Alder House?” has two valid years. Ask **Which year?** and offer **2024**, **2025** or **Show both**. For 2025, show the row with **Tax assessed**, **Payments** and **Balance due** separately. Quote the field the user asked for. If they ask for “liability” and the form never uses that word, show the relevant labels and ask which they mean. Never equate a balance with an assessment or calculate a liability from a guess.

## What works today

In build 19, [Chat](../Sources/MLXPro/Workspace.swift) resends document text with the conversation. [ChatLibrary](../Sources/MLXPro/ChatLibrary.swift) allows 24 KB of extracted text across a chat. The [text worker](../Runtime/inference.py) caps the prompt and reply together at the smaller of the model limit and 8,192 tokens. [Find in Files](../Sources/MLXPro/SourceSearch.swift) ranks loaded lines by word overlap. [PDFReader](../Sources/MLXPro/PDFReader.swift) already finds pages and can recognize tables. It flattens the result to text. Capturing structured cells and page coordinates before that step is the key change for reliable citations.

## What I tested on this Mac

All input was fictional and already separated into passages. No personal documents, fine-tuning, downloaded weights or changes to the installed app. These tests isolate search and generation. They do not measure OCR, parsing or a production citation UI.

**28 passages, 22 questions.** Sixteen questions have a single known source. Eight use names, dates or codes. Eight use different wording. Four ask for missing information and two are ambiguous. A retrieval hit requires the specific source row. All methods saw the same text.

| Method | Exact, first | Paraphrase, first | Correct source in top three |
| --- | ---: | ---: | ---: |
| SQLite FTS5 with BM25 | 6/8 | 2/8 | 10/16 |
| Apple English sentence embedding | 3/8 | 4/8 | 10/16 |
| BM25 + Apple | 6/8 | 3/8 | 13/16 |
| BGE small English v1.5 on MLX | 8/8 | 8/8 | 16/16 |
| BM25 + BGE | 7/8 | 5/8 | 16/16 |
| BM25 + BGE with year and item-code checks | 8/8 | 5/8 | 16/16 |

The experiment combined up to eight results per method using [reciprocal rank fusion](https://www.elastic.co/docs/reference/elasticsearch/rest-apis/reciprocal-rank-fusion) with constant 60. Weak word matches sometimes displaced the best semantic result. BGE alone still returned candidates for all four missing questions. Explicit year and code checks eliminated two. A similarity rank is never proof that the source contains an answer.

**384 look-alike statement rows, 30 new queries.** Each site had eight years and two fee types. Plain BM25 ranked the right row first 15 times. BGE did so 21 times. Restricting candidates to the requested site and year yielded 30/30 with either method. Exact matching on all three fields also scored 30/30. This test used clean, structured metadata and regular wording. It demonstrates the value of preserving fields. It does not show that metadata can always be recovered from a scan.

**Generation from the same top three eligible excerpts.** I used both original 4-bit models with greedy decoding, no history or tools and a 96-token answer budget. With the same short-answer prompt, Gemma 4 E2B answered 15 of 16 and identified the right source on those 15. Qwen3 0.6B answered three and returned “Not found” on 13. This was manual inspection on one prompt, counting a correct source label even with different punctuation. Both models picked different years when a question omitted the year. A second prompt requiring verbatim extracts sometimes returned only a field name, and even a correctly copied amount could refer to the wrong year. The app should own disambiguation, field selection and citation links.

The sample is small, English-only and synthetic. It favors clear labels and short passages. It cannot establish a general model ranking. Use the scores to design the next test, never as an accuracy claim.

## Proposed build order

1. **Start with one chat.** A paperclip adds a file to this chat. A separate action saves it to a project. Show the active scope above the composer, with file count, progress, **Check scan** and **Remove**. Keep all existing chats readable. Do not silently index training sets, attachments in other chats or the Mac. Treat a full-document summary as a different operation from a lookup. For a short file that fits, use all its text. For a long summary, process sections with coverage tracking. [LM Studio documents its short and long file paths](https://lmstudio.ai/docs/app/basics/rag).
2. **Preserve evidence.** Reuse the local reader. Save a file ID and revision, display name, page, heading, block order, source spans and page rectangles where available. Retain table title, headings, row keys, column labels, original string, currency, unit and uncertain or empty cells. Keep raw extracted text separate from normalized search text. For other formats cite a section or paragraph. Never invent page numbers. [Apple Vision document recognition](https://developer.apple.com/videos/play/wwdc2025/272/) is the starting point on macOS 26. Provide text search and clear limitations on older releases.
3. **Index locally.** Use a scoped SQLite store alongside [ChatArchive](../Sources/MLXPro/ChatArchive.swift). Store document versions, passages, fields and embeddings separately from the transcript. Index passages by heading and paragraph, starting near 250 tokens with modest overlap. Keep each table row with its headers. Never split an amount from its label. Use [FTS5](https://www.sqlite.org/fts5.html) for terms and codes. Try normalized 384-dimensional vectors with an exact cosine scan before adding a vector database. At 10,000 passages the float32 vectors use about 15 MB before text and index overhead.
4. **Choose a search model.** Compare BGE against a supported [MLX Swift embedder](https://github.com/ml-explore/mlx-swift-lm/blob/main/skills/mlx-swift-lm/references/embeddings.md) on representative files. [Apple sentence embeddings](https://developer.apple.com/documentation/naturallanguage/nlembedding/sentenceembedding%28for%3A%29) depend on availability. Keep exact search usable without an extra download. Record embedding model, revision, tokenizer, pooling, dimensions and document parser version. [Ollama also recommends matching the encoder at index and query time](https://docs.ollama.com/capabilities/embeddings). Changing the chat model should never require re-indexing. Rebuild incompatible indexes in the background, then switch versions atomically.
5. **Search on every question.** Resolve permitted sources first. Apply explicit names, years, versions and IDs to trustworthy fields before truncating results. Search for alternative values across the full allowed scope when a key is missing. Request clarification for collisions. Use meaning-based ranking for paraphrases and literal matching for identifiers. Merge and deduplicate results, keeping headings with the evidence. Measure alternatives to fixed rank fusion. Count tokens with the active model template, reserve the answer budget and use only the relevant excerpts. Do not replay entire source files every turn. [Contextual retrieval research](https://www.anthropic.com/research/contextual-retrieval) informs the use of document context with passages.
6. **Show the evidence.** Generate clickable links from internal source IDs. A click shows the saved excerpt with its row and column labels. Offer the original page if a verified local file revision is available. Label changed or missing originals. For structured facts, copy the exact field, retain its context and show competing values when appropriate. Check generated claims against cited evidence. If support is missing, show “I couldn’t find that in these files.” If a scan is doubtful, let the user check the page. A citation proves the location, not the interpretation.
7. **Share only by choice.** Start with local Chat. Keep ordinary API requests unchanged. Later add explicit collection access per key, separate from MCP grants. Enforce permissions before fetching text, ranking, caching or opening a citation. Keep retrieval at the cluster coordinator and disclose that selected prompt tokens reach the workers. Treat document content as untrusted data, disable external tools for private file questions by default and never let a document grant access. Follow the [OWASP RAG security guidance](https://cheatsheetseries.owasp.org/cheatsheets/RAG_Security_Cheat_Sheet.html).
8. **Control retention.** On removal, revoke search access immediately, cancel pending indexing and clear linked text, vectors, full-text entries and caches. Test FTS5 deletion on supported macOS versions. Explain which past messages and quotes remain. Offer a separate way to remove saved quotes. Never delete the user's original document.

## Before release

Use fresh, reviewed fixtures with real page layouts, OCR mistakes, repeated headers, merged cells, refunds, decimals, older revisions, similar names, missing years, inaccessible documents and conflicting values. Score source recall, correct field and value, citation support, unanswered questions and unnecessary refusals separately. Measure startup, time to first answer, peak memory and re-index cost on supported Macs. Require zero cross-project access and zero invented source links in the release suite. Test revocation during a search, restart and re-import, malicious instructions inside files, history moves and model switches.

## Reproduce the study

Run [the probe](../Tests/retrieval_probe.py) with the existing MLX Python environment. The baseline needs NumPy, SQLite FTS5, Swift and macOS. The optional [BGE experiment](../Tests/retrieval_bge.py) uses a trusted local gguf-py reader and the cached [F16 fixture](https://huggingface.co/unsloth/bge-small-en-v1.5-GGUF). It is specific to these weights. The reader handles the container because the installed MLX loader rejected this file directly. MLX computes the embeddings with a WordPiece tokenizer, query prefix and CLS pooling following the [model card](https://huggingface.co/BAAI/bge-small-en-v1.5). This experimental implementation has not been checked for full numeric parity with a reference runtime. Keep it outside the shipping app.

```sh
python -IB Tests/retrieval_probe.py
python -IB Tests/retrieval_probe.py --reader "$GGUF_PY" --model "$BGE_FILE" --similar
python -IB Tests/retrieval_probe.py --reader "$GGUF_PY" --model "$BGE_FILE" --chat "$CHAT_MODEL"
python -IB Tests/retrieval_probe.py --reader "$GGUF_PY" --model "$BGE_FILE" --chat "$CHAT_MODEL" --quote
```

Set the variables to local paths. Use each installed text model folder in turn. The probe only prints synthetic examples. It never opens the chat or training database.
