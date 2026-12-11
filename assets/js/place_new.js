import { t } from "./i18n.js"

export function createPlaceNewHook() {
  return {
    mounted() {
      const locateBtn = this.el.querySelector("#locate-btn")
      const locateStatus = this.el.querySelector("#locate-status")
      if (!locateBtn) return

      locateBtn.addEventListener("click", () => {
        if (!navigator.geolocation) {
          locateStatus.textContent = t("Geolocation not supported")
          return
        }
        locateStatus.textContent = t("Locating...")
        locateBtn.disabled = true
        navigator.geolocation.getCurrentPosition(
          ({coords: {latitude, longitude, accuracy}}) => {
            locateStatus.textContent = t("Located (±%{meters}m)", { meters: Math.round(accuracy) })
            this.pushEvent("locate", {lat: latitude, lon: longitude, accuracy})
          },
          (err) => {
            locateStatus.textContent = t("Error: %{message}", { message: err.message })
            locateBtn.disabled = false
          },
          {enableHighAccuracy: true, timeout: 15000}
        )
      })
    },

    updated() {
      const btn = this.el.querySelector("#locate-btn")
      if (btn) btn.disabled = false
    }
  }
}
