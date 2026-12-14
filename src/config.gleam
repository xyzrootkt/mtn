import db
import envoy
import gleam/io
import gleam/list
import gleam/result
import gleam/string
import types

const default_system_prompt =
  "You are MTN, an AI assistant for a discord server. Do not use emdashes, keep answers and reasoning short."

pub fn get() -> Result(types.Config, Nil) {
  use token <- result.try(envoy.get("DISCORD_TOKEN"))
  use prefix <- result.try(envoy.get("DISCORD_PREFIX"))
  use id <- result.try(envoy.get("DISCORD_BOT_ID"))
  use ai_key <- result.try(envoy.get("AI_KEY"))
  use ai_model <- result.try(envoy.get("AI_MODEL"))
  use ai_url <- result.try(envoy.get("AI_URL"))
  use database <- result.try(envoy.get("DB_FILE"))
  let system_prompt =
    envoy.get("AI_SYSTEM_PROMPT")
    |> result.unwrap(default_system_prompt)
  let admin_ids =
    envoy.get("AI_ADMIN_IDS")
    |> result.unwrap("")
    |> string.split(",")
    |> list.map(string.trim)
    |> list.filter(fn(s) { s != "" })

  case db.connect(database) {
    Ok(conn) ->
      Ok(types.Config(
        token,
        prefix,
        id,
        admin_ids,
        conn,
        types.AiAPI(ai_key, ai_model, ai_url, system_prompt),
      ))
    Error(err) -> {
      io.println_error("Failed to connect to database: " <> string.inspect(err))
      Error(Nil)
    }
  }
}
