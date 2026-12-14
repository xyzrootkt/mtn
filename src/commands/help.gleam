import gleam/list
import gleam/string
import glyde
import glyde/api
import glyde/message
import helpers
import types

fn make_help(commands: List(types.Command)) -> String {
  commands
  |> list.map(fn(cmd) { "`!" <> cmd.name <> "` — " <> cmd.description })
  |> string.join("\n")
}

pub fn execute_with(
  cfg: types.Config,
  api: glyde.Api,
  msg: glyde.Message,
  commands: List(types.Command),
) -> Result(message.Message, api.CallFailure) {
  let content = make_help(commands)

  helpers.msg_sanitized("**Available commands:**\n" <> content, api, msg, cfg)
}

pub fn execute(
  cfg: types.Config,
  api: glyde.Api,
  msg: glyde.Message,
) -> Result(message.Message, api.CallFailure) {
  execute_with(cfg, api, msg, [])
}

pub fn command() -> types.Command {
  types.Command(
    name: "help",
    description: "Displays available commands",
    execute: execute,
  )
}
