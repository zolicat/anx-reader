// Only completed renders count towards the limit. Keep the visible spread pinned.
export class PDFPageCache {
    #pages = new Map()
    #loading = new Map()
    #visible = new Set()
    #closed = false
    #limit

    constructor(limit = 8) { this.#limit = limit }

    pin(indices) {
        this.#visible = new Set(indices)
        this.#trim()
    }

    #trim() {
        for (const [index, page] of this.#pages) {
            if (this.#pages.size <= this.#limit) break
            if (this.#visible.has(index)) continue
            this.#pages.delete(index)
            page.release()
        }
    }

    async load(index, render) {
        if (this.#closed) throw new Error('PDF closed')
        const cached = this.#pages.get(index)
        if (cached) {
            this.#pages.delete(index)
            this.#pages.set(index, cached)
            return cached.url
        }
        if (this.#loading.has(index)) return this.#loading.get(index)
        const task = Promise.resolve().then(render).then(page => {
            if (this.#closed) {
                page.release()
                throw new Error('PDF closed')
            }
            this.#pages.set(index, page)
            this.#trim()
            return page.url
        }).finally(() => this.#loading.delete(index))
        this.#loading.set(index, task)
        return task
    }

    close() {
        this.#closed = true
        for (const page of this.#pages.values()) page.release()
        this.#pages.clear()
    }
}
