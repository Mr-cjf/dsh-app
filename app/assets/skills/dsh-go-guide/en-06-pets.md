# Pets

Pick a pet to keep you company in chats. When a turn finishes, fails, or waits for your approval or answer, it pops up a bubble. It can also float outside the app.

## Choose a pet

<!-- nav: commonSettings,botsPets -->
`Settings › Pets` · [Open](dshgo://open/pets)

Tap **Pets** in the Appearance group of Settings, or touch and hold the pet in a chat and choose **Pet settings**. Choose a pet first; the other settings appear below it.

- Choose **Terminal pet**, a pet you brought in with **Import**, or **None**.
- **Size**: **Small**, **Standard** or **Large**. Standard by default. If a pet looks too small or too big, choose **Custom** and drag the slider to 50–300% of Standard; the preview above follows, and it saves when you let go.
- **Quiet mode**: animations only, no bubbles.

The pet, size and Quiet mode apply both in and outside the app.

## In chats

- The pet sits above the composer; drag it left or right to move it.
- Tap a bubble to jump to its chat; swipe up to dismiss it.
- Touch and hold the pet for **Change pet**, **Hide for 1 hour** and **Pet settings**. While it's hidden, **Show now** appears on the pet page.

## Show outside the app (Android)

1. On the pet page, turn on **Show outside the app** (off by default).
2. Allow "Display over other apps" when asked. If phone control's accessibility service is on, no extra permission is needed. Without permission, the switch turns itself off and shows **Not allowed**.
3. Under **When to show**, choose **When active** (default) or **Always**. When active: shows while a reply is running, a bubble is up, or there was activity in the last 5 minutes.

The floating pet hides while the app is in the foreground and during phone control tasks.

Floating pet: tap to play with it, tap twice to open the chat that needs you most (approvals and questions first); drag it and it snaps to the edge and stays there; drag it onto the × or touch and hold and choose **Hide for today** to hide it for the day. Tap **Restore** on the pet page to bring it back.

On Android 13 and later, if the switch still won't turn on after visiting system settings, **Switch disabled** appears on the pet page. Tap it for brand-specific steps to **Allow restricted settings**.

## Action wheel and screenshot questions (Android)

Touch and hold the floating pet. A fan of round buttons opens toward the inside of the screen, each with its name on the outer side. Keep your finger down and slide toward an action: it grows and its name is highlighted; release to choose it. Slide back onto the pet or outside the fan before releasing to cancel. If you release without sliding, the fan stays open: tap an action, or tap anywhere else to close it. The fan mirrors at the opposite screen edge; tapping and ordinary dragging are unchanged. Small screens or large fonts use a scrollable list when the fan will not fit; release without sliding, then scroll and tap.

Choose **Screenshot & ask DSH App** to hide the pet and wheel, capture the current screen and automatically return to the app with the image as a pending attachment in a new chat. Type your question, then tap Send. Nothing is sent to AI automatically, and the previous conversation's draft is not overwritten. Existing text and attachments in the new-chat draft are kept; attachment limits are reported if the image cannot be added.

Capture requires Android 11 or later and phone control's accessibility service to be enabled. Overlay permission alone is not enough. Pages protected against screenshots are not bypassed. The image uses only the app's private temporary cache, which is removed once read into the draft; it is not saved to the gallery. If a phone blocks opening the app from the background, tap the notification to continue.

## Quick ask, bubble decisions and voice (Android floating window)

Long-press the floating pet and choose Quick ask to open its input bar. The target line names the conversation and host; switch to a new conversation if needed. Messages go through normal chat and appear in its history. If the host or connection changes, reopen the bar to confirm the target. Back or a tap outside closes the bar.

Approval bubbles show complete tool arguments when a request can be handled there. Missing or lengthy arguments and requests needing detailed interaction open the app instead. Simple single-choice questions can be answered in the bubble. Expired requests cannot be submitted.

The microphone uses the phone's installed offline speech model and does not fall back to a cloud provider. If the model is unavailable, follow the setup guidance. If Android blocks background recording or returns silence, a separate foreground recording dialog brings recognized text back to the input bar. Sending still requires your action, and an existing chat draft is preserved.

## Workshop

The Workshop holds community-made theme packs and pixel pets. Open “Theme Workshop” in theme settings, or **Workshop** in pet settings.

The page has three tabs:

- **Browse**: look around, search, and filter by Themes or **Pixel pets**. Tap an item for its description, author, license and size, and tap **Get** to download and install it. A pet is added to the pets you can choose; you're asked first when something already on this phone would be overwritten. Browsing and installing need no sign-in.
- **Installed**: what came from the Workshop onto this phone. A new version, or an item withdrawn by its author or a reviewer, is marked here; open an item to update or uninstall it. This tab works offline.
- **My uploads**: what you sent in and where each one stands in review. Sign in with your GitHub account first.

To submit: tap **Submit** under **Browse** or **My uploads**. Pick a theme pack you saved or imported, or a pet you imported. You can also tap **Choose a file** to pick a ZIP directly, without importing it first. Only a name is needed: the English name, ID, author, license and source link are optional, and when left empty they become the other name, an ID made from the name, your GitHub username, Author permission and your GitHub page. Then check the packed result, tick **I confirm I have the right to share this** and send it. A pet uses its first idle frame by default; you can turn it off. A theme renders a sample conversation for its cover. Review, replace, or remove a theme cover before submitting; you can still submit if generation fails. Once it passes the format checks it is listed right away under **Browse**; if someone reports it, a reviewer looks and takes it down with a reason if needed. To take one back, open it and tap **Withdraw**.

If the phone's record of an unfinished submission can't be read, or keeps failing to clear, that step offers **Let go of this record**. It only deletes the record on this phone (if the phone's submission records can't be read as a whole, it clears the unfinished records of every account on this phone, and the confirmation says so) and doesn't ask the Workshop to cancel anything: if the Workshop already received the submission, it stays under **My uploads**; if not, you'll need to submit again.

Submitting, viewing your uploads and reporting need a GitHub account. Tap **Sign in with GitHub** and the app shows a code: open GitHub's verification page, enter the code and authorize, then come back to the app. This sign-in can only read your public GitHub profile (username and account number), not your repositories. It is kept on this phone; you can sign out in **My uploads**, and to withdraw the authorization completely, revoke it under Applications in your GitHub settings.

The first time you submit, view your uploads or report something, the app also asks you to confirm one thing: the Workshop tells who you are by your GitHub account, by sending your GitHub sign-in credential to the Workshop service, which asks GitHub whose it is. The page shows both addresses, the Workshop's and GitHub's, and the credential isn't sent to the Workshop until you tap **Agree and continue**. You can browse and install without agreeing.

If something is wrong with an item (infringement, unsuitable content), tap **Report** in its details and say why. A reviewer handles the report; an item isn't taken down automatically because it was reported.
