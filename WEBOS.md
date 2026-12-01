# Childcare on WebOS

The silo imports src/childcare and the root MIT license from HeyPuter/everything commit 4942b165249ac1bec4109063cee242824877309e. Run npm ci, npm test -- --maxWorkers=2 --testTimeout=30000, and npm run build. Vite packages the local UI modules, icons and Lucide notices. The hosted build starts with an empty register.

The .childcare file carries an app and version identifier, school settings, the upstream collections and their attendance/activity day partitions, and document and photo bytes, including generated thumbnails. The WebOS mount in webos/index.mjs uses Files for named documents and accepted revisions. webos/editor.js calls the viewer's mountJsonProject and projectAttachments helpers. Each load checks collection/partition names, duplicate IDs and attendance references, prepares a new native store and checks file sizes before showing the register. Upstream in-memory storage retains older partitions after a view unloads them. The register supports manual check-in/out, rosters, activity logging, rooms, staff and tuition. Family portal accounts, invitations, sending messages, public family access and payment processing are separate service candidates.

## Signed pickup decisions and generated editions

PostgreSQL stores revisioned primitive facts and field membership. A field’s key is the owner, Files item, field path and first accepted revision. Member keys retain center, collection and record scope, plus stable IDs for named array members. A guardian’s links to individual children are separate from other guardians’ links and from each child’s attendance. Attendance partitions use a center and day, with one record per child or staff member per day. Event order and local clock times survive export. Tuition uses exact integer cent values, including whole-yen validation.

An attachment path within a center identifies its original digest. Attachment visibility changes by revision. The same relative path can exist independently in another center. Hosted uploads preserve the original bytes and store a generated display thumbnail separately when available.

A pickup decision is keyed by register, center and decision ID. The database validates the specific guardian and child, preserves the accepted event and takes the signed actor from the accepted Files revision. The receipt shows the child and center from that edition. Workers can record a pickup for a guardian already approved by the owner. Approval changes remain with the register owner. Revocation leaves earlier decisions readable, including an owner’s exact reimport and a copy delivered under a current read grant. An imported historical record identifies the signed importer in Pickup decisions. Live checkout, the child profile and the local kiosk all require the approved guardian path in WebOS.

## Physical phone replay

1. In a disposable account, open Office → Childcare. Add a synthetic child, open Documents, and upload a fixture. Open Check-in, check in that child, and save a .childcare document in My files.
2. Close the app. In a fresh sign-in open the document from Files and check the child, document and checked-in status. Check out with a fixture pickup name, save and reopen. Confirm the attendance history.
3. Try Save as against a separate occupied filename with an edit pending. Check the existing file is intact and recover the pending edit.
4. In a guest tab add a synthetic child and save. Close and reopen from temporary Files. Verify a fresh guest cannot see that file or account files.
