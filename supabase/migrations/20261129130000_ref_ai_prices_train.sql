-- forvex-apps ref data: the prices of the models forVEX Train calls through the AI gateway.
--
-- Data, not a rule. A price change is a new row with a later effective_from, never an edit.
-- Without a row the gateway still records the call, with cost_usd null and a warning.
--
-- The realtime model bills text and audio tokens at different rates, and ref.ai_prices has
-- one input and one output rate per model. So the gateway records a realtime call as two
-- rows: model 'gpt-realtime-2' for its text tokens and 'gpt-realtime-2:audio' for its audio
-- tokens. (If more apps need this, a later core migration can add audio-token columns.)
--
-- Sources, checked 2026-11-29 (verify against https://developers.openai.com/api/docs/pricing):
--   gpt-5.4 and gpt-5.4-mini: two price lists agree (spendlint.dev, verified 2026-11-08 from
--   OpenAI's page; pricepertoken.com).
--   gpt-realtime-2 audio: tokencost.app. Its text rates, gpt-4o-mini-transcribe and tts-1
--   are OpenAI's last published list prices for those models; Paul to confirm.

BEGIN;

INSERT INTO ref.ai_prices (provider, model, effective_from, input_usd_per_mtok, cached_input_usd_per_mtok,
                           output_usd_per_mtok, audio_usd_per_minute, usd_per_1k_chars, source_url) VALUES
  ('openai', 'gpt-5.4',                 '2026-01-01',  2.50, 0.25,  15.00, NULL, NULL,  'https://developers.openai.com/api/docs/pricing'),
  ('openai', 'gpt-5.4-mini',            '2026-01-01',  0.75, 0.075,  4.50, NULL, NULL,  'https://developers.openai.com/api/docs/pricing'),
  ('openai', 'gpt-realtime-2',          '2026-01-01',  4.00, 0.40,  16.00, NULL, NULL,  'https://developers.openai.com/api/docs/pricing'),
  ('openai', 'gpt-realtime-2:audio',    '2026-01-01', 32.00, 0.40,  64.00, NULL, NULL,  'https://developers.openai.com/api/docs/pricing'),
  ('openai', 'gpt-4o-mini-transcribe',  '2026-01-01',  1.25, NULL,   5.00, NULL, NULL,  'https://developers.openai.com/api/docs/pricing'),
  ('openai', 'tts-1',                   '2026-01-01',  NULL, NULL,   NULL, NULL, 0.015, 'https://developers.openai.com/api/docs/pricing')
ON CONFLICT (provider, model, effective_from) DO NOTHING;

COMMIT;
