import assert from 'node:assert/strict'
import test from 'node:test'
import { PDFPageCache } from '../src/pdf-cache.js'

test('long forward and backward reading evicts unused pages and keeps a spread', async () => {
    const cache = new PDFPageCache()
    const live = new Set()
    const render = i => () => {
        assert.ok(!live.has(i))
        live.add(i)
        return { url: i, release: () => assert.ok(live.delete(i)) }
    }
    cache.pin([0, 1])
    for (let i = 0; i < 64; i++) {
        const index = Math.min(i, 63 - i)
        assert.equal(await cache.load(index, render(index)), index)
        assert.ok(live.size <= 8 && live.has(0))
        if (i > 0) assert.ok(live.has(1))
    }
    cache.close()
    assert.equal(live.size, 0)
})

test('shared render, retry on failure, and close during render', async () => {
    const cache = new PDFPageCache()
    let renders = 0, releases = 0
    const render = () => ({ url: ++renders, release: () => releases++ })
    await assert.rejects(cache.load(1, () => { throw Error('render') }))
    assert.deepEqual(await Promise.all([cache.load(1, render), cache.load(1, render)]), [1, 1])
    const last = cache.load(2, render)
    cache.close()
    await assert.rejects(last, /closed/)
    assert.equal(releases, 2)
})
