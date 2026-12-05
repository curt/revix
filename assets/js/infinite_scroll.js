/**
 * InfiniteScroll LiveView hook — observes a sentinel element and pushes
 * "load_more" to the LiveView when it scrolls into view. A #load-more button
 * inside the sentinel does the same for keyboard and assistive-tech users,
 * and an #activity-feed-status region says "Loading more…" while a page is
 * in flight.
 *
 * Guards against firing again while a page is already in flight: `loading`
 * is set on trigger and cleared in the pushEvent reply callback, since the
 * sentinel's own markup never changes between pages (same id/hook), so
 * LiveView's diff can skip re-patching it and `updated()` won't reliably fire.
 */
export function createInfiniteScrollHook() {
  return {
    mounted() {
      this.loading = false
      this.button = this.el.querySelector("#load-more")
      this.onClick = () => this.loadMore()

      this.observer = new IntersectionObserver(([entry]) => {
        if (entry.isIntersecting) this.loadMore()
      }, { rootMargin: "200px" })
      this.observer.observe(this.el)
      this.button?.addEventListener("click", this.onClick)
    },

    destroyed() {
      this.observer?.disconnect()
      this.button?.removeEventListener("click", this.onClick)
    },

    loadMore() {
      if (this.loading) return
      this.loading = true
      this.setStatus("Loading more…")
      this.pushEvent("load_more", {}, () => {
        this.loading = false
        this.setStatus("")
      })
    },

    setStatus(text) {
      const status = this.el.querySelector("#activity-feed-status")
      if (status) status.textContent = text
    }
  }
}
