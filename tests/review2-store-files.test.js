import { expect, it } from 'vitest';
import { fileUrl, projectFile, replaceProjectFiles, saveFile } from '../src/files.js';

it('keeps attachments scoped to the open project and restores their bytes', async () => {
  replaceProjectFiles(new Map());
  const file = new File(['fixture text'], 'fixture.txt', {type:'text/plain'});
  const ref = await saveFile(file, {area:'students',owner:'fixture'});
  const blob = projectFile(ref.path);
  expect(await blob.text()).toBe('fixture text');
  await expect(fileUrl(ref)).resolves.toMatch(/^blob:/);
  replaceProjectFiles(new Map());
  await expect(fileUrl(ref)).rejects.toThrow('open project');
  replaceProjectFiles(new Map([[ref.path,blob]]));
  expect(await projectFile(ref.path).text()).toBe('fixture text');
});
