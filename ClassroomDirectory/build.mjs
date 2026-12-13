import { copyFile, mkdir, readFile, writeFile } from 'node:fs/promises'
const source = new URL('../StudyBuddy/Classroom/', import.meta.url)
const rules = JSON.parse(await readFile(new URL('classroom.json', source)))
const template = await readFile(new URL('classroom-phone.html', source), 'utf8')
await mkdir(new URL('./public/', import.meta.url), {recursive: true})
let dogImage = '/classroom-dog.png'
try {
  await copyFile(new URL('../Resources/Chihuahua/dog_1_idle.png', source), new URL('./public/classroom-dog.png', import.meta.url))
} catch (error) {
  if (error.code !== 'ENOENT') throw error
  dogImage = ''
}
const page = template.replace('__CLASSROOM_RULES__', JSON.stringify({
  path: rules.path, codeLength: rules.codeLength, alphabet: rules.alphabet, maxNameLength: rules.maxNameLength,
  heartbeatSeconds: rules.heartbeatSeconds, maxGoalLength: rules.maxGoalLength,
  furOptions: rules.furOptions, outfitOptions: rules.outfitOptions, dogImage
}).replaceAll('<', '\\u003c'))
await writeFile(new URL('./public/index.html', import.meta.url), page)
// The widget's background transfer carries no room or subscription identifiers.
await writeFile(new URL('./public/widget-wake.txt', import.meta.url), '1')
