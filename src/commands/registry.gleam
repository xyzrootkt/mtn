import commands/cancel
import commands/clear
import commands/confirm
import commands/help
import commands/ping
import types

pub fn all() -> List(types.Command) {
  [
    ping.command(),
    help.command(),
    clear.command(),
    confirm.command(),
    cancel.command(),
  ]
}
