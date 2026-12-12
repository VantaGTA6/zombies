-- Test fixture: requires cycle_b, which requires this module back.
return { b = require("fixtures/cycle_b") }
