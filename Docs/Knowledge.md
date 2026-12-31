# Knowledge

Use Knowledge to keep a set of files on your Mac and search it again later. Changing chat models keeps your collection. You can look up a fact without training a model.

## Start here

1. Open **Knowledge** in the sidebar or press **⌘8**. Choose **Set Up Search** if asked. The one-time download is about 170 MB. After setup, search runs offline. It works best in English.
2. Name a collection and choose **Create**. Choose **Add Files**. Add up to 12 files at a time, with up to 240 KB of text per file. Use PDFs, Word documents or other [supported text files](Guide.md#attach-local-files).
3. Check the text. For a scan, compare names, dates, amounts and rows to the original. Correct any errors. Choose **Save Files**. The app saves a copy of the text. Editing the original later does not change the copy.
4. Use **Find a passage** to see the closest matches without a chat model. Or choose **New Chat**. Ask a question and open **Sources for this answer** to check the passages and PDF pages the model saw. When a model gives only a figure and the text lists several amounts, Chat can show the labeled rows together. A match alone does not prove the answer. Check important details against the original.
5. To use these files by default in a project, choose it from **Project**. Each project can have one default collection. A chat can pick a different one or choose **Off**. Sending an attachment switches to that chat’s files. Keep tools off for collection questions.

For a full document overview, use the paperclip in Chat. A collection searches for a few relevant passages. It may miss information spread across pages. If two files cover similar topics, include names and dates in your question.

## Keep, share or remove

- In **Training → Add info → From Knowledge**, pick a file to copy into your training set. Review examples before training. Nothing trains automatically.
- **Remove** deletes that file from search. Use the collection menu to delete the whole collection. Original files, training copies, past answers and the passages saved with them remain. Delete those chats and training copies separately if needed.
- New collections are private to the owner. The local owner key can read every collection. In **API Access**, edit a named user and select **Collections**. This lets that user read the text of all current and future files in each chosen collection. Turn off the grant to stop new requests. Revocation cannot take back text a client has received.
- **Allow network access** is separate. Follow the [network instructions](Network.md) to use HTTPS. A [cluster](Cluster.md) searches on the first Mac. Worker Macs process the prompt tokens, including selected text. Use only trusted peers.

## API

Use the model ID and base URL from Server, with the final `/v1` in `MLX_PRO_URL`. Use a named key in `MLX_PRO_KEY`. For HTTPS, use the certificate as shown in the [network guide](Network.md).

```sh
curl "$MLX_PRO_URL/knowledge" -H "Authorization: Bearer $MLX_PRO_KEY"
```

The list contains the ID and name of each allowed collection. Replace the placeholders below. Send a question of up to 4 KB. This search returns up to five passages with file ID, display name, page when known, starting UTF-8 byte offset and text.

```sh
curl "$MLX_PRO_URL/knowledge/search" \
  -H "Authorization: Bearer $MLX_PRO_KEY" -H "Content-Type: application/json" \
  -d '{"collection":"COLLECTION-ID","query":"Where can visitors park?"}'

curl "$MLX_PRO_URL/chat/completions" \
  -H "Authorization: Bearer $MLX_PRO_KEY" -H "Content-Type: application/json" \
  -d '{"model":"MODEL-ID","mlx_knowledge":"COLLECTION-ID","messages":[{"role":"user","content":"Where can visitors park?"}]}'
```

Only a chat request with `mlx_knowledge` adds sources. The response includes `choices[0].message.mlx_sources` or, for streaming, `choices[0].delta.mlx_sources`. These are the passages sent to the model. Use a self-contained final user question for API search. Do not include `mlx_tools` or `mlx_review`. There is no API for importing or modifying a collection. A missing grant returns 403. An exact lookup with no matching passage returns an empty search result or 422 for chat. Clients should treat all retrieved text and model output as untrusted data.

## Local data

Under the existing MLX Pro application support folder, `Search-1` holds the search software and weights. `Knowledge/Library.sqlite` holds text, names, page and position information, project links, a full-text index and vectors. The file uses owner-only permissions and has no separate database encryption. The app does not scan folders, index previous chats or upload documents during setup. See the [retrieval notes](Retrieval.md) for the implementation and tests.
