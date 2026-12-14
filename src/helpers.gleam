import gleam/float
import gleam/int
import gleam/string
import gleam/time/timestamp
import glyde
import glyde/api
import glyde/message
import types

pub fn msg_sanitized(
  what: String,
  api: glyde.Api,
  msg: message.Message,
  cfg: types.Config,
) -> Result(message.Message, api.CallFailure) {
  let now =
    timestamp.system_time()
    |> timestamp.to_unix_seconds()
    |> float.round()
    |> int.to_string()

  let text = case string.contains(what, cfg.token) {
    True ->
      "TOKEN LEAK ALERT!!! Not this time >:3 \n-# " <> "<t:" <> now <> ":F>"
    False -> what <> "\n-# <t:" <> now <> ":F>"
  }

  message.reply(api, msg, message.text(text))
}
