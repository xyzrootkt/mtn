import envoy
import gleam/result
import types

pub fn get() -> Result(types.Config, Nil) {
  use token <- result.try(envoy.get("DISCORD_TOKEN"))
  use prefix <- result.try(envoy.get("DISCORD_PREFIX"))
  use ai_key <- result.try(envoy.get("AI_KEY"))
  use ai_model <- result.try(envoy.get("AI_MODEL"))
  use ai_url <- result.try(envoy.get("AI_URL"))

  Ok(types.Config(token, prefix, types.AiAPI(ai_key, ai_model, ai_url)))
}
