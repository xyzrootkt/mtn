import gleam/float
import gleam/int
import gleam/time/timestamp
import glyde
import glyde/api as gapi
import glyde/message
import helpers
import types

pub fn execute(
  cfg: types.Config,
  api: glyde.Api,
  msg: glyde.Message,
) -> Result(message.Message, gapi.CallFailure) {
  helpers.msg_sanitized("Pong!", api, msg, cfg)
}

pub fn command() -> types.Command {
  types.Command("ping", "Returns bot latency", execute)
}
