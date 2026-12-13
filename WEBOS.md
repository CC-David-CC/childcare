# Childcare on WebOS

## Set up a room

Use a signed-in WebOS account with access to this app.

Choose **Rooms → Add a room**. On a phone, open **More** to find Rooms. Enter a name and an age range, then choose **Add room**. If the name is blank, focus returns to **Name** without an inline explanation. Your age range stays in place.

Open the room card, choose **Room settings**, change **Ages** and choose **Save**. **Cancel** in the room dialog drops the unfinished change immediately. After reopening the project, check the age range on the room card. Open **Today** to see the room’s activity view.

### Save and reopen the project

Apply the form first. Then choose **Save** on the top project toolbar, name a new project and wait for confirmation. Use **Open** to pick it again. If WebOS cannot confirm a save, keep the editor open and retry.

With this WebOS update, closing the editor warns you about unfinished changes in this form. A project save asks you to finish or cancel the form first. Cancelling the form leaves earlier applied edits marked **Unsaved changes**. The reminder can linger after cancellation. Save again to keep those earlier edits. An unfinished form exists only in the open window and can be lost on reload.

### Compatibility checked on December 13, 2026

This workflow passed in isolated Chromium 141 sessions on Intel UHD Graphics 620 at 390 and 1366 CSS pixels and with SwiftShader software rendering at 390, 820 and 1366. The smaller layouts used touch emulation. Some native controls measured under 44 pixels tall. Physical phones, assistive technology and live project edits remain unverified here.

Each run used synthetic data and simulated project storage. Checks covered invalid input, cancellation, a failed save, retry, editing and reopening. The room was empty. No child, family, attendance, staffing or tuition record was used.

The editor registered no desktop command for this task. An agent using the interface should apply the same form and wait for the project save confirmation.

The silo imports src/childcare and the root MIT license from HeyPuter/everything commit 4942b165249ac1bec4109063cee242824877309e. Run npm ci, npm test -- --maxWorkers=2 --testTimeout=30000, and npm run build. Vite packages the local UI modules, icons and Lucide notices. The hosted build starts with an empty register.

The .childcare backup carries an app and version identifier, school settings, the upstream collections and their attendance and activity day partitions, and document and photo bytes, including generated thumbnails. The WebOS mount in `webos/index.mjs` uses the viewer's `createAppProjectStore` for signed-in catalog projects and Files for named documents and the guest session. `webos/editor.js` calls the viewer's `mountJsonProject` and `projectAttachments` helpers. Each load checks collection and partition names, duplicate IDs and attendance references, prepares a new native store and checks file sizes before showing the register. Upstream in-memory storage retains older partitions after a view unloads them. The register supports manual check-in and checkout, rosters, activity logging, rooms, staff and tuition. Family portal accounts, invitations, sending messages, public family access and payment processing are separate service candidates.

## Signed pickup decisions and generated editions

PostgreSQL stores revisioned primitive facts and field membership. A field’s key is the owner, Files item, field path and first accepted revision. Member keys retain center, collection and record scope, plus stable IDs for named array members. A guardian’s links to individual children are separate from other guardians’ links and from each child’s attendance. Attendance partitions use a center and day, with one record per child or staff member per day. Event order and local clock times survive export. Tuition uses exact integer cent values, including whole-yen validation.

An attachment path within a center identifies its original digest. Attachment visibility changes by revision. The same relative path can exist independently in another center. Hosted uploads preserve the original bytes and store a generated display thumbnail separately when available.

A pickup decision is keyed by register, center and decision ID. The database validates the specific guardian and child, preserves the accepted event and takes the signed actor from the accepted Files revision. The receipt shows the child and center from that edition. Workers can record a pickup for a guardian already approved by the owner. Approval changes remain with the register owner. Revocation leaves earlier decisions readable, including an owner’s exact reimport and a copy delivered under a current read grant. An imported historical record identifies the signed importer in Pickup decisions. Live checkout, the child profile and the local kiosk all require the approved guardian path in WebOS.

Catalog and named Files revisions use the same Childcare codec and pickup rules. The current owner and accepted revision are checked before displaying pickup history. **Team projects** applies the existing manager, member and grant checks, and a worker saves a personal copy before submitting a change against the shared base revision. The accepted contribution records the worker’s signed identity. A stale draft stays open for a separate save. Catalog **Download** generates the portable backup on request.

From the checkout dialog, **Record missed or refused pickup** saves the time and reason while the child remains checked in. A completed handover still requires an approved pickup. **Pickup decisions** shows each outcome with its signed author and source revision. **Download decisions** exports a CSV for the selected day that can be attached to a Records delivery.

After account retirement, Childcare preserves the accepted editions that support recorded pickups, addressed records and authorized team recovery. It removes private drafts and releases attachments whose bytes have no remaining references. The remaining temporal facts reconstruct the original accepted checksums, pickup actors and document bytes. Current team grants still control recovery.

## Physical phone replay

1. Sign in as the designated manager and open **Management → Client Services → Childcare**. Create a practice register and add a synthetic child, a fixture document and an approved pickup. Check the child in and save.
2. Share the saved register with the designated front-desk worker. In the worker session, take a personal working copy, try the unauthorized pickup, then record and submit the approved pickup from the saved copy.
3. Sign in again as the manager. Use **Open** in Childcare to check the accepted register, **Pickup decisions** to verify the authenticated worker and revision, and **Download** for the editable backup.
4. In a guest tab add a synthetic child and save to temporary Files. Reopen it and verify a fresh guest session cannot see it.
