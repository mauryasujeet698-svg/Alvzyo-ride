"use strict";

const endpoint = "https://czbelhtemzklcmssumpc.supabase.co/functions/v1/ride-share";
const token = new URLSearchParams(location.hash.slice(1)).get("token");
const statuses = {
  accepted: "Driver assigned",
  driver_arriving: "Driver on the way to pickup",
  arrived: "Driver at pickup",
  in_progress: "Trip in progress",
  completed: "Trip completed",
  cancelled: "Trip cancelled",
  cancelled_by_customer: "Trip cancelled",
  cancelled_by_driver: "Trip cancelled",
};
const activeStatuses = new Set(["accepted", "driver_arriving", "arrived", "in_progress"]);
const node = (id) => document.getElementById(id);
const markers = new Map();
let map;
let positioned = false;

function coords(point) {
  if (Number.isFinite(point?.latitude) && Number.isFinite(point?.longitude)) {
    return [point.latitude, point.longitude];
  }
  return null;
}

function marker(label, point, color) {
  const position = coords(point);
  const existing = markers.get(label);
  if (!position) {
    if (existing) map?.removeLayer(existing);
    markers.delete(label);
    return;
  }
  if (existing) {
    existing.setLatLng(position);
  } else {
    const layer = L.circleMarker(position, {
      radius: label === "Driver" ? 9 : 7,
      color: "#fff", weight: 2, fillColor: color, fillOpacity: 1,
    }).addTo(map).bindTooltip(label);
    markers.set(label, layer);
  }
}

function render(snapshot) {
  const { ride, driver, driver_location: position } = snapshot;
  const active = activeStatuses.has(ride.status);
  node("status").textContent = statuses[ride.status] ?? "Trip unavailable";
  node("details").hidden = false;
  node("pickup").textContent = ride.pickup_address ?? "Unavailable";
  node("destination").textContent = ride.destination_address ?? "Unavailable";
  node("driver").textContent = driver
    ? [driver.name, driver.vehicle_category, driver.vehicle_model, driver.vehicle_color, driver.vehicle_registration].filter(Boolean).join(" · ")
    : "Driver details unavailable";
  const recorded = Date.parse(position?.recorded_at ?? "");
  const fresh = active && coords(position) && Number.isFinite(recorded) && Date.now() - recorded <= 120000;
  node("location").textContent = fresh
    ? new Date(recorded).toLocaleTimeString()
    : active ? "Driver GPS is outdated or unavailable" : "Live location has ended";
  if (!map && (coords(ride.pickup) || coords(ride.destination))) {
    node("map").hidden = false;
    map = L.map("map");
    L.tileLayer("https://tile.openstreetmap.org/{z}/{x}/{y}.png", {
      maxZoom: 19, attribution: '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors',
    }).addTo(map);
  }
  if (map) {
    marker("Pickup", ride.pickup, "#147e59");
    marker("Destination", ride.destination, "#b73348");
    marker("Driver", fresh ? position : null, "#155eef");
    if (!positioned && markers.size) {
      map.fitBounds(L.latLngBounds([...markers.values()].map((m) => m.getLatLng())), {
        padding: [32, 32], maxZoom: 16,
      });
      positioned = true;
    }
  }
  return active;
}

async function refresh() {
  try {
    const response = await fetch(endpoint, {
      headers: { "X-Ride-Share-Token": token },
      credentials: "omit", cache: "no-store", referrerPolicy: "no-referrer",
      signal: AbortSignal.timeout(8000),
    });
    if (response.status === 404 || response.status === 410) {
      node("status").textContent = response.status === 410 ? "This trip link has expired" : "This trip link is unavailable";
      node("map").hidden = true;
      node("details").hidden = true;
      return;
    }
    if (!response.ok) throw new Error("refresh");
    const data = await response.json();
    if (!render(data.snapshot)) return;
  } catch {
    node("status").textContent = "Could not refresh the trip. Retrying…";
    node("location").textContent = "Driver GPS is outdated or unavailable";
    marker("Driver", null);
  }
  setTimeout(refresh, 15000);
}

if (/^[A-Za-z0-9_-]{40,60}$/.test(token ?? "")) {
  void refresh();
} else {
  node("status").textContent = "This trip link is unavailable";
}
