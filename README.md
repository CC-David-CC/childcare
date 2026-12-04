# Childcare for WebOS

Keep enrolment, attendance, room, staff, activity, and tuition records in one register. Open **Management → Client Services → Childcare**, add a child, and record attendance for the day.

Signed-in users save and reopen registers from Childcare. PostgreSQL records each accepted edition. **Download** generates an editable `.childcare` backup with the original documents and photos. Existing `.childcare` projects open from **My files**. Anon registers stay in temporary Files for the guest session.

Add approved pickups on a child’s **Family** tab. During checkout, choose a person from that list. WebOS keeps the child checked in if the person has no approval for that child. A signed-in front-desk worker can submit the pickup through an explicitly shared register. Use **Pickup decisions** on a saved register to see who submitted the accepted decision and which revision recorded it.

Name the default register and add centers in the center bar. Each center keeps its own enrolments, attendance, tuition ledger, attachments, currency, and calendar. Use **Center report** to review attendance and recorded tuition amounts across centers. A `.childcare` export includes every center in the register.

With Node 24.22.3, run `npm ci`, `npm test -- --maxWorkers=2`, and `npm run build`. The JavaScript editor is packaged for the WebOS Desktop document host. [Integration and review notes](WEBOS.md)

[Original HeyPuter source revision](https://github.com/HeyPuter/everything/tree/4942b165249ac1bec4109063cee242824877309e/src/childcare) · [MIT license](LICENSE) · [Third-party notices](public/legal)
