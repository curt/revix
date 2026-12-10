// How a waypoint is named on the map: its own name, else its kind.

import { t } from "./i18n.js"

const KIND_LABELS = { start: "Start", end: "End", stop: "Stop", marked: "Waypoint", gap: "Recording gap" }

/** The label for a waypoint's kind; an unknown kind is a plain waypoint. */
export function kindLabel(kind) {
  return t(KIND_LABELS[kind] ?? KIND_LABELS.marked)
}

/** The waypoint's name, or its kind's label when it has none. */
export function waypointName(waypoint) {
  return waypoint.name ?? kindLabel(waypoint.kind)
}
