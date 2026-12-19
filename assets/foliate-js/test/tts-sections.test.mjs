import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { runInNewContext } from 'node:vm'

// Run the actual WebView bridge with deterministic section loads.
const code = readFileSync(new URL('../src/book.js', import.meta.url), 'utf8')
const bridge = code.slice(code.indexOf('window.prevSection ='), code.indexOf('window.clearSearch ='))

function open(sections, start = 0) {
    let index = start
    const move = async dir => {
        if (sections[index + dir]) index += dir
    }
    const view = {
        book: { sections },
        renderer: {
            getContents: () => [{ index, doc: sections[index] }],
            nextSection: () => move(1),
            prevSection: () => move(-1),
        },
        initTTS() {
            const doc = sections[index]
            if (this.tts?.doc === doc) return
            this.tts = {
                doc, start: () => doc[0], end: () => doc.at(-1),
                next: () => undefined, prev: () => undefined,
                from: () => doc[0],
            }
        },
        lastLocation: {},
    }
    view.initTTS()
    const ctx = { reader: { view } }
    ctx.window = ctx
    runInNewContext(bridge, ctx)
    return ctx
}

test('skips consecutive empty sections both ways, including repeated prose', async () => {
    const page = open([['a', 'b'], [], [], ['b', 'c']])
    assert.equal(await page.ttsNext(), 'b')
    assert.equal(await page.ttsNext(), '')
    assert.equal(await page.ttsPrev(), 'b')
    assert.equal(await page.ttsPrev(), '')
    assert.equal(await page.ttsNextSection(), 'b')
    assert.equal(await page.ttsPrevSection(), 'a')
})

test('empty opening page advances to text and an all-empty book terminates', async () => {
    assert.equal(await open([[], ['text']]).ttsHere(), 'text')
    assert.equal(await open([[], []]).ttsHere(), '')
})

test('stop during a section load prevents further automatic navigation', async () => {
    const page = open([['text'], [], ['next']])
    const pending = page.ttsNext()
    page.ttsStop()
    assert.equal(await pending, '')
    assert.equal(page.reader.view.renderer.getContents()[0].index, 1)
})
