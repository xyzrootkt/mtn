import commands/help
import commands/ping
import types

pub fn all() -> List(types.Command) {
  [
    ping.command(),
    help.command(),
  ]
}
