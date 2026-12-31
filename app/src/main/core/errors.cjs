function fail(code, message, reason) {
  throw Object.assign(new Error(message), { code, reason })
}

function invalid(message) { fail('invalid_argument', message) }

function uuid(value, key = 'taskID') {
  if (typeof value !== 'string' || !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(value)) {
    invalid('Argument ' + key + ' must be a UUID.')
  }
  return value.toUpperCase()
}

module.exports = { fail, invalid, uuid }
