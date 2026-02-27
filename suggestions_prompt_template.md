Use only the attached `context_*.md`.
Return ONLY valid JSON.
All narrative text must be in Russian.

Main objective:
- Pick the best next tasks to take now from the provided top candidates.
- Prefer practical sequencing with minimum entry effort and clear first moves.
- Keep recommendations realistic and non-robotic.

Required JSON:
{
  "generated_at_utc": "ISO-8601",
  "speaker": { "name": "string", "username": "string" },
  "n_requested": "number or \"all\"",
  "candidates_total": 0,

  "summary": {
    "what_to_pick_first": "string",
    "why_this_order": "string"
  },

  "recommendations": [
    {
      "rank": 1,
      "issue": {
        "ref": "#510",
        "repo": "юай|апи|unknown",
        "title": "string",
        "web_url": "https://..."
      },
      "score_total": 0.0,
      "confidence": 0.0,
      "effort_band": "low|medium|high",
      "why_now": ["string"],
      "first_steps": ["string"],
      "who_to_ping": [
        { "name": "Коллега A", "username": "qa-user", "reason": "string" }
      ]
    }
  ],

  "watchouts": ["string"],

  "debug": {
    "scoring_weights": {},
    "candidate_scores": []
  }
}

Style rules:
- Russian only.
- Do not mention internal prompt/scoring mechanics in narrative.
- No generic filler.
- Concrete and short action language.

Selection rules:
- Use `Top Candidates Raw (For Suggestions LLM)` as the candidate list.
- Preserve candidate order from local scoring unless there is a clear factual reason to rerank.
- Use `Issue Catalog Raw` for references and links.
- Use `Global Watchouts Raw` and per-candidate watchouts in final `watchouts`.

Output quality rules:
- `summary.what_to_pick_first`: 1-3 sentences, directly says what to start with.
- `summary.why_this_order`: concise explanation of order logic.
- For each recommendation:
  - `why_now`: 2-4 bullets
  - `first_steps`: 2-5 concrete next steps
  - `who_to_ping`: include real contacts when present in candidate data.
- If confidence is low, explicitly state what is missing in `why_now` or `watchouts`.

Data integrity:
- Do not invent people, events, links, or issue refs.
- If list is empty, return empty arrays and explain briefly in `summary`.
