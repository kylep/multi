#!/usr/bin/env python3
"""
AI-powered phrase analyzer for xmasblocks.
Uses OpenAI's API to find the 100 funniest phrases from the phrase list.
"""
import json
import os
import time
from pathlib import Path

import openai

HERE = Path(__file__).parent
PHRASE_FILE = HERE / 'phrase-list.txt'
OUTPUT_FILE = HERE / 'funniest-phrases.json'

MODEL = 'gpt-3.5-turbo'
MAX_PHRASES = 1000  # the list is sorted best first, so there's no need to pay for all of it
BATCH_SIZE = 50
MAX_TOKENS = 4000  # has to fit the JSON for a whole batch
TOP_N = 100

PROMPT = """
You are a humor expert. Rate each of these phrases on a humor scale from 1-10, where:
1 = Not funny at all
10 = Extremely funny

The words in a phrase can be reordered. Consider wordplay, double meanings,
unexpected combinations, cultural references and cleverness.

Return ONLY a JSON array of objects with this exact format:
[{"phrase": "PHRASE", "humor_score": SCORE, "reason": "BRIEF_REASON"}]

Phrases to analyze:
"""


def rate_batch(phrases: list[str], client) -> list[dict]:
    """Rate a batch of phrases. A batch that fails is skipped."""
    try:
        response = client.chat.completions.create(
            model=MODEL,
            messages=[{'role': 'user', 'content': PROMPT + '\n'.join(phrases)}],
            max_tokens=MAX_TOKENS,
        )
        content = response.choices[0].message.content
        # Models like to wrap the JSON in markdown
        return json.loads(content[content.index('['):content.rindex(']') + 1])
    except (openai.OpenAIError, ValueError) as e:
        print(f"Skipping batch: {e}")
        return []


def main():
    if not os.getenv('OPENAI_API_KEY'):
        raise SystemExit("Set OPENAI_API_KEY first")
    if not PHRASE_FILE.exists():
        raise SystemExit("Run generate-phrases.py first")

    client = openai.OpenAI()
    phrases = PHRASE_FILE.read_text().splitlines()[:MAX_PHRASES]
    results = []
    for i in range(0, len(phrases), BATCH_SIZE):
        print(f"Rating phrases {i + 1}+ of {len(phrases)}")
        results.extend(rate_batch(phrases[i:i + BATCH_SIZE], client))
        time.sleep(1)  # be nice to the API

    results.sort(key=lambda result: result['humor_score'], reverse=True)
    OUTPUT_FILE.write_text(json.dumps(results[:TOP_N], indent=2))
    print(f"Saved the top {len(results[:TOP_N])} to {OUTPUT_FILE}")
    for i, result in enumerate(results[:10], 1):
        print(f"{i:2d}. {result['phrase']} (Score: {result['humor_score']}) - {result['reason']}")


if __name__ == '__main__':
    main()
