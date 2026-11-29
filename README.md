# Childcare for WebOS

Keep enrolment, attendance, room, staff, activity, and tuition records in one register. Open **Office → Childcare**, add a child, and record attendance for the day.

Save an editable `.childcare` project in **My files**. Reopen it from Files to view the register and its documents and photos. Signed-in registers belong to the WebOS workspace. Anon registers are temporary within the guest session.

Name the default register and add centers in the center bar. Each center keeps its own enrolments, attendance, tuition ledger, attachments, currency, and calendar. Use Center report to review attendance and recorded tuition amounts across centers. The whole register remains in one editable file.

With Node 24.22.3, run `npm ci`, `npm test -- --maxWorkers=2`, and `npm run build`. The JavaScript editor is packaged for the WebOS Desktop document host. [Integration and review notes](WEBOS.md)

[Original HeyPuter source revision](https://github.com/HeyPuter/everything/tree/4942b165249ac1bec4109063cee242824877309e/src/childcare) · [MIT license](LICENSE) · [Third-party notices](public/legal)
