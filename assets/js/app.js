// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html";
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import topbar from "../vendor/topbar"
// <altcha-widget> for signup; the external build keeps styles and its worker
// out of inline code, so the CSP stays strict.
import "altcha/external"
import { createImageSortHook } from "./image_sort.js"
import { createPlaceSearchHook } from "./place_search.js"
import { installFocusElement } from "./focus_element.js"
import { installCopyText } from "./copy_text.js"
import { installPasswordReveal } from "./password_reveal.js"
import { installLocaleChoice } from "./locale_choice.js"
import { installFlashClose } from "./flash_close.js"
import { createPlaceNewHook } from "./place_new.js"
import { createInfiniteScrollHook } from "./infinite_scroll.js"
import { createCompanionPickerHook, createTagPickerHook } from "./companion_picker.js"
import { createConfirmDialogHook, installConfirmDialogTriggers } from "./confirm_dialog.js"
import { createReplyDialogHook } from "./reply_dialog.js"
import { installSiteNavigation, preserveThemeState } from "./site_navigation.js"
import { createVisibilityToggleHook } from "./visibility_toggle.js"
import { preserveTextareaSize } from "./textarea_resize.js"
import { installLiveViewHold, preserveHeldState } from "./liveview_hold.js"
import { connectParams, createTimezoneHook } from "./browser_timezone.js"
import { createLocalDateHook, localizeDates } from "./local_date.js"
import { createUnsavedChangesHook } from "./unsaved_changes.js"

const Hooks = {}

Hooks.ImageSort = createImageSortHook()
Hooks.PlaceSearch = createPlaceSearchHook()
Hooks.PlaceNew = createPlaceNewHook()
Hooks.InfiniteScroll = createInfiniteScrollHook()
Hooks.CompanionPicker = createCompanionPickerHook()
Hooks.TagPicker = createTagPickerHook()
Hooks.ConfirmDialog = createConfirmDialogHook()
Hooks.ReplyDialog = createReplyDialogHook()
Hooks.VisibilityToggle = createVisibilityToggleHook()

Hooks.Timezone = createTimezoneHook()
Hooks.LocalDate = createLocalDateHook()
Hooks.UnsavedChanges = createUnsavedChangesHook()

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  params: connectParams(csrfToken),
  hooks: Hooks,
  dom: {
    onBeforeElUpdated(fromEl, toEl) {
      preserveTextareaSize(fromEl, toEl)
      preserveHeldState(fromEl, toEl)
      preserveThemeState(fromEl, toEl)
    },
  },
})

// Show progress bar on live navigation and form submits
topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// Hold button clicks until their LiveView is connected and idle, then replay them
installLiveViewHold(document)
installConfirmDialogTriggers(document)
installSiteNavigation(document)
installFocusElement(document)
installCopyText(document)
installPasswordReveal(document)
installLocaleChoice(document)
installFlashClose(document)

// Show author-only dates (e.g. draft "Updated") in the browser's zone
localizeDates(document)

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
// if (process.env.NODE_ENV === "development") {
//   window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
//     // Enable server log streaming to client.
//     // Disable with reloader.disableServerLogs()
//     reloader.enableServerLogs()
//
//     // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
//     //
//     //   * click with "c" key pressed to open at caller location
//     //   * click with "d" key pressed to open at function component definition location
//     let keyDown
//     window.addEventListener("keydown", e => keyDown = e.key)
//     window.addEventListener("keyup", _e => keyDown = null)
//     window.addEventListener("click", e => {
//       if(keyDown === "c"){
//         e.preventDefault()
//         e.stopImmediatePropagation()
//         reloader.openEditorAtCaller(e.target)
//       } else if(keyDown === "d"){
//         e.preventDefault()
//         e.stopImmediatePropagation()
//         reloader.openEditorAtDef(e.target)
//       }
//     }, true)
//
//     window.liveReloader = reloader
//   })
// }


import L from "leaflet";
// The plugin's UMD build extends the global L that Leaflet sets.
import "leaflet.markercluster";
import { setupCooperativeTouch } from "./map_touch.js";
import { setupMapTheme } from "./map_theme.js";
import { fitBoundsAndLockZoom, setupResizeRelock } from "./map_zoom.js";
import { buildPopupContent } from "./map_popup.js";
import { combinedBounds, loadGpxLayers, parseMapTraces } from "./gpx_layer.js";
import { addGeoFeatures, clustersWaypoints, createPinLayers } from "./map_cluster.js";
import { setupTraceSlider } from "./trace_slider.js";

// Fix for default marker icons in webpack/esbuild environments
delete L.Icon.Default.prototype._getIconUrl;
L.Icon.Default.mergeOptions({
  iconRetinaUrl: "/images/marker-icon-2x.png",
  iconUrl: "/images/marker-icon.png",
  shadowUrl: "/images/marker-shadow.png",
});

// Initialize your map when DOM is ready
document.addEventListener("DOMContentLoaded", () => {
  const mapElement = document.getElementById("map");
  if (mapElement) {
    const map = L.map("map").setView([0, 0], 2);
    setupCooperativeTouch(map)
    setupMapTheme(map)

    L.tileLayer("https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png", {
      attribution:
        '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors',
      maxZoom: 19,
    }).addTo(map);

    // Define custom red marker icon
    const redIcon = L.icon({
      iconUrl: "/images/marker-icon-2x-red.png",
      shadowUrl: "/images/marker-shadow.png",
      iconSize: [25, 41],
      iconAnchor: [12, 41],
      popupAnchor: [1, -34],
      shadowSize: [41, 41],
    });

    // Fetch GeoJSON data and the trace GPX files, then fit the map to both.
    const pins = createPinLayers(L, map);
    const geoUrl = mapElement.dataset.geoUrl || "?geo";
    const geoLoaded = fetch(geoUrl, {
      headers: {
        Accept: "application/geo+json",
      },
    })
      .then((response) => response.json())
      .then((data) => addGeoFeatures(L, data, pins, { focusIcon: redIcon, popup: buildPopupContent }))
      .catch((error) => {
        console.error("Error loading GeoJSON:", error);
      });

    const mapTraces = parseMapTraces(mapElement.dataset.traces);
    const waypointGroup = clustersWaypoints(mapTraces) ? pins.cluster : null;
    const traceLayers = loadGpxLayers(L, map, mapTraces, fetch, waypointGroup);

    // Fit map bounds to show all markers and traces, and lock zoom-out past that fit
    Promise.all([geoLoaded, traceLayers]).then(([, traces]) => {
      const layers = [pins.cluster, pins.focus, ...traces.map((trace) => trace.layer)];
      const bounds = combinedBounds(L, layers);
      if (bounds.isValid()) {
        const fitOptions = { padding: [50, 50] };
        fitBoundsAndLockZoom(map, bounds, fitOptions);
        setupResizeRelock(map, () => combinedBounds(L, layers), fitOptions);
      }

      // A trace's own page has a slider for moving along it.
      const slider = document.getElementById("trace-slider");
      if (slider && traces.length === 1) {
        setupTraceSlider({
          L,
          map,
          slider,
          info: document.getElementById("trace-position"),
          segments: traces[0].parsed.segments,
          waypoints: traces[0].parsed.waypoints,
          timezone: slider.dataset.timezone,
        });
      }
    });
  }
});
