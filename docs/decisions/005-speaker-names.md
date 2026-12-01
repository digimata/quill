# ADR-005 :: Speaker names

Last updated: `2026.12.01`

> A person can give names to the speaker labels of a session's transcript.
> The hub stores the names in `speakers.json` beside the audio.
> `transcript.json` keeps its labels. The names are also the labeled data
> that a later version needs to recognize speakers by voice.

## 1. Decision

- Names are per session. Each name belongs to one label of one transcript:
  `"speaker 1": "Sam"`. Several labels can have the same name, because the
  model sometimes splits one voice into two labels.
- The hub stores the names in `speakers.json` in the session folder:
  `{"schema_version": 1, "names": {"speaker 1": "Sam"}}`. No file means no
  names.
- `transcript.json` stays canonical and unchanged. Its `speaker` values stay
  labels. The hub renders `transcript.md` with the names in place of the
  labels, and writes it again when the names change.
- The catalog has a copy of the names, so the session object can show them
  (`speakers`) and `GET /v1/people` can list every name. Like the rest of the
  catalog, it is rebuilt from the folders.
- Clients set names with `PUT /v1/sessions/{id}/speakers` and show
  `speakers[label]` when there is one, else the label
  ([hub-api.md](../hub-api.md)).

## 2. Rationale

- **Labels are what the model gives.** It knows that voices differ, not who
  they are. A name is a fact a person adds. Keeping it in its own file keeps
  the model's output and the person's input apart.
- **The folder is the source of truth.** Names live beside the audio and the
  transcript, so a copied or backed-up folder keeps them, and a rebuilt
  catalog finds them again.
- **Per session is enough now.** The same label in two sessions is not the
  same person: `speaker 1` is only the first voice the model heard.
- **The names are training data.** Each named label points at stretches of
  audio of one known person. A later version can compute a voice embedding
  for each named speaker (on the GPU server) and compare new sessions'
  speakers against them. It would suggest names, and a person would confirm
  them. That is not built yet. The names given now are what it will need.

## 3. Design implications

- A new transcription of a session keeps `speakers.json`. Its labels can
  differ from the old ones. Names of labels the new transcript does not have
  stay in the file but apply to nothing.
- `GET /v1/people` merges names that differ only in letter case. It does not
  merge "Sam" and "Sam Lee": the person decides.
- Names are not a security boundary. Anyone on the tailnet who can read a
  recording can name its speakers.

## 4. When to Revisit

Reconsider when voice recognition is built (names may then need a person id
across sessions), or if one session needs names for the same label at
different times (the model merged two voices).
