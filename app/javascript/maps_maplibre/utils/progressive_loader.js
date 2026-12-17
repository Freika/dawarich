// Fetch the first page for its page count, then deliver bounded groups in order.
// Each group causes one H3 polygon rebuild, even if responses arrive out of order.
export class ProgressiveLoader {
  constructor({ onProgress }) {
    this.onProgress = onProgress
    this.abortController = new AbortController()
  }

  async load(fetchPage, { batchSize, maxConcurrent, maxPoints }) {
    const { signal } = this.abortController
    const fetch = (page) => fetchPage({ page, per_page: batchSize, signal })
    const first = await fetch(1)
    if (signal.aborted) return
    const last = Math.min(first.totalPages, Math.ceil(maxPoints / batchSize))
    let loaded = 0
    const deliver = (data) => {
      const newData = data.slice(0, maxPoints - loaded)
      loaded += newData.length
      this.onProgress({ newData, loaded })
    }
    deliver(first.data)
    for (let page = 2; page <= last && !signal.aborted; page += maxConcurrent) {
      const length = Math.min(maxConcurrent, last - page + 1)
      const batch = await Promise.all(
        Array.from({ length }, (_, i) => fetch(page + i)),
      )
      if (signal.aborted) return
      deliver(batch.flatMap((result) => result.data))
    }
    return { loaded, truncated: first.totalPages > last }
  }

  cancel() {
    this.abortController.abort()
  }
}
