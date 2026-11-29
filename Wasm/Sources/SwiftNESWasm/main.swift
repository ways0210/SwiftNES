// Intentionally empty. The module is built as a WASI reactor (see
// Package.swift), so `main` never runs: the host calls `_initialize`, then the
// exports in Exports.swift. Globals live in Exports.swift rather than here
// because top-level variables in main.swift are only initialized by `main`.
