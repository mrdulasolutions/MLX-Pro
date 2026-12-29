# Teach a model with your own examples

Training helps a model practice a skill, like how to answer a support email. It saves a small add-on for the model. You can switch back to the original at any time.

Want to see how it works first? Open **Training**, pick **Use Sample**, then pick a text model and start training. The sample has four examples. It takes five steps.

## 1. Add info

Open **Training → Add info**. Choose **New Set** to keep a topic separate. Give it a short name like *Help desk*. Paste a few lines or choose **Add Files**. Try this short note.

> Our team takes calls on weekdays. On Saturday, please email the team. We reply on Monday.

Choose **Make Drafts** to use the text model running on this Mac. If it’s off, pick one and choose **Start Model & Make Drafts**. This starts the local server. It stays on when the drafts are done. If a cluster is running, stop it first.

The model writes questions. The app takes answers from sentences in your notes or files. **Draft options** lets you pick a topic and ask for up to five examples per part. A long file may have many parts. If you stop early, open **Review** to see what was saved.

You can also choose **Write an Example** or go to **Chat** and choose **Use as Training Example** below a reply. Check the set name before saving. This copies one question and answer. Earlier messages and files stay in Chat.

### Read a scanned PDF

In **Add info**, choose **View** or **Check Text** next to the file. Compare each marked page with the original on the left. Fix mistakes on the right before you make examples. To replace a file after making examples, first review what **Remove File** will delete. On macOS 26 or later, the app can also read tables. Check each row against the PDF. The app keeps the first row with each table example, so check that it names the columns. Blank cells and unclear scans can lead to missing information.

### Look up a number or name

Choose **Find in Files** in **Add info** or **Try it**. Type words from the file, like “total due”. You can also search from a document preview in Chat. The search shows up to 12 matches from loaded text, with PDF page numbers and table headings when available. Check the amount and its label against the source page. If you quit the app, add the file again to search it.

### Change your mind about a file

Choose **Remove File** in **Add info**, **Review** or **Train**. For a long list, open **Files in this set** first. If you have examples from that file, check how many will be deleted before you confirm. This removes those drafts, approved answers and quotes from this set. **Clear** only clears the input.

The original, other sets, previous exports and trained add-ons stay in place. If training has started, stop the run before you edit the set. To make a version without that file, remove the file and train again from the original model. Check for copies you made by hand or added from Chat.

Older examples from version 0.6.0 are grouped by file name when they have a saved source quote. Use **View Examples** to check them. If an old example no longer has a source, remove it on its own in **Review**.

## 2. Review

Read each pair. For example, the question “When will you answer my Saturday email?” might get the answer “We reply on Monday.” Check that the answer still makes sense on its own. Use **Read the source** to check the original quote.

- Choose **Edit** to fix a mistake. Remove names, passwords and other details you want to keep private. Turn off **Keep the original quote with this example** if you want to remove that quote and its source name.
- Choose **Approve** or **Save & Approve** when the example is ready. **Save Draft** keeps it out of training. Use **Undo Approval** to take it back out.
- Choose **Test Only** for a different question with a known answer. The model won’t practice it. The app uses it to check progress. **Back to Drafts** removes it from that check. Editing clears both approval and test status.
- Choose **Export Approved** if you want a copy. The app creates a new folder with a `train.jsonl` file. Only the approved questions and answers go in it.

If an answer is a long code, broken words or repeated text, go back to the source. Fix it or choose **Undo Approval**. Ask about a topic in several ways. Keep a fresh question for the last step.

## 3. Train

Choose **Next · Train**. Check the number of approved examples. If the server is on, wait for others to finish before you stop it. Stopping it ends their access too.

Pick the text model you want to teach. It can be different from the one that wrote the questions. Each run starts with the original. Choose **Start Training** and check the details before you confirm. Leave MLX Pro open. Stopping a run keeps your examples and earlier add-ons.

With **Test Only** questions, MLX Pro compares the original model and the training steps it checks. It keeps the step that comes closest to your sample answers. If no step beats the original, it skips saving. Without those questions, it uses the final step and can’t tell whether the model improved. It reloads the add-on and checks for empty or repeating replies before it saves.

## 4. Try it

Ask your new question and choose **Compare Answers**. Check which reply is more useful. Also try a question on a different topic. Training can make some replies worse. If you see an error, fix the examples and train again.

Choose **Try in Chat** to open a new chat with the add-on. Your add-on shows the set name and run number, like *Help desk · Run 1*. To switch back, stop the server and choose **Original model** from the **Add-on** menu in Chat. Keep the original model installed. It holds the weights the add-on needs.

Before saving a new add-on, MLX Pro asks three unrelated questions and, when possible, one question from your set. It checks for empty replies, repeating text and an identical answer to all three unrelated questions. An older add-on gets the three checks when you load it for Chat or Server. A failed check leaves the server off. Nothing changes in your saved add-on. The checks can miss mistakes, so try your own questions too.

If an add-on fails a check, stop the server when it’s safe and choose **Use Original Model** in Chat. You keep your draft and the old chat stays in History. If the draft was empty, Chat can copy the question and files from the last stuck reply. Review your question before sending it again. Review the examples before you train again. A new run leaves old add-ons unchanged.

A model can still get facts wrong. For exact or changing details, use **Find in Files** and read the source. You can also attach the latest file in Chat and check the answer against it.

## Delete a trained model

1. Open **Models** and find **Trained models**. You can also go to **Training → Try it** and pick a **Saved add-on**.
2. Find the run you want to remove. If the server is using it, stop the server when it’s safe. Wait for any training or test to finish.
3. Click **Delete…**. Check the name and run number. Choose **Move to Trash** or **Cancel**.

Only that add-on goes to the Trash. You keep the original model, other runs, files, and examples. If you picked that add-on in Chat, the app switches back to the original model and keeps your draft. You can still read old chats in History.

To restore the add-on, return its folder from the Trash to the app’s **Adapters** folder with the same name. Refresh **Models** and reopen the chat. You need the original model too.

## What stays on this Mac

Drafting and training use one Mac. Drafts use the local model without tools or chat history. Comparison runs both versions one at a time. The app does not post the test question in Chat.

The app keeps your notes and file choices in memory until you clear them or quit. It saves examples, including drafts, source names and any kept quotes, in **Training Sets** in the app’s data folder. These are local files with access limited to your Mac account. Clearing the notes leaves saved examples in place.

Use **Delete Set** in the set menu to remove the saved examples and quotes. Your source files, exports and add-ons stay in place. Add-ons from that set now show the folder name. A trained model may repeat private details. Check what it says before you let anyone else use it. Use only models and data you have permission to train with.

## File limits and advanced settings

- Add up to 12 text files, PDFs with text or scans, Word files (`.docx`) or RTF files. Choose a PDF of up to 500 pages that allows copying. Each file may have up to 240 KB of extracted text. Notes have the same limit. Use up to 120 parts in one batch.
- Each example must fit in 512 tokens, including the model’s own formatting. A token is a small piece of text. Shorten the numbered example if the app flags it.
- A step uses one example. The app suggests four passes for up to 16 approved examples and two passes for larger sets, up to 10,000 steps. The starting learning rate is 0.00001. More layers need more memory. A higher learning rate can change replies faster. Start with the suggested settings. A lower loss means the model fits the examples better. Check its answers on new questions too.
- **Choose Folder** uses every row in `train.jsonl`. Check the whole file first. You can include `valid.jsonl` for a separate check. Use one UTF-8 JSON object per line and one format per file. Pick one of the formats below.

```json
{"messages":[{"role":"user","content":"When do you take calls?"},{"role":"assistant","content":"We take calls on weekdays."}]}
```

```json
{"prompt":"When do you take calls?","completion":"We take calls on weekdays."}
```

```json
{"text":"We take calls on weekdays."}
```

For chat and prompt pairs, the model practices the final answer. For a text file in the last format, it practices the full text. See the [MLX LM guide](https://github.com/ml-explore/mlx-lm/blob/v0.32.2/mlx_lm/LORA.md) for more about LoRA and QLoRA.
