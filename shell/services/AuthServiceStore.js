// Intentionally not `.pragma library`: QML JavaScript imports get a private
// module instance per importing component. shell.qml's instance retains the
// authentication services; a third-party plugin importing this file receives
// a separate empty store rather than a shared path to credential-bearing QML.

var services = ({})
var trustedIds = ({})
// Calls made to a service before it was put, in order, a few at most.
var pending = ({})
var pendingLimit = 16

function has(id) {
  return services[String(id || "")] !== undefined
}

function put(id, service) {
  var key = String(id || "")
  if (!key || !service) return
  trustedIds[key] = true
  if (services[key] && services[key] !== service && typeof services[key].destroy === "function")
    services[key].destroy()
  services[key] = service
  var held = pending[key] || []
  delete pending[key]
  for (var i = 0; i < held.length; i++) call(key, held[i].method, held[i].arg, false)
}

// Call METHOD(ARG) on the service ID. A service not put yet gets the call
// once it is, when QUEUE is true; only the newest pendingLimit calls are
// held. Returns whether the call was made or held, false for one that threw,
// and never the service or what it returned, so a caller holds nothing of a
// credential-bearing service.
function call(id, method, arg, queue) {
  var key = String(id || "")
  var name = String(method || "")
  var service = services[key]
  if (service) {
    if (typeof service[name] !== "function") return false
    try {
      service[name](arg)
    } catch (e) {
      console.warn("authentication service " + key + " " + name + "() threw:", e)
      return false
    }
    return true
  }
  if (!queue || !key || !name) return false
  var held = pending[key] || []
  held.push({ method: name, arg: arg })
  while (held.length > pendingLimit) held.shift()
  pending[key] = held
  return true
}

// Drop the calls held for ID, so a window hidden or turned off before it
// was built never shows what was asked of it before. Returns whether any
// were held.
function cancel(id) {
  var key = String(id || "")
  var held = pending[key] !== undefined
  delete pending[key]
  return held
}

function isTrusted(id) {
  return trustedIds[String(id || "")] === true
}

function ids() {
  return Object.keys(services)
}

function updateManifest(id, manifest) {
  var service = services[String(id || "")]
  if (service && "manifest" in service) service.manifest = manifest
}

function destroy(id) {
  var key = String(id || "")
  var service = services[key]
  if (service && typeof service.destroy === "function") service.destroy()
  delete services[key]
  delete pending[key]
}

function destroyAll() {
  var keys = ids()
  for (var i = 0; i < keys.length; i++) destroy(keys[i])
}
