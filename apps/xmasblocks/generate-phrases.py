#!/usr/bin/env python3
"""
Finds phrases that can be spelled with the Christmas blocks.

    ./generate-phrases.py                       # everything, to phrase-list.txt
    ./generate-phrases.py --with santa          # only phrases using SANTA
    ./generate-phrases.py --max-words 4 --spare 1 --with moist
"""
import argparse
import json
import math
import time
import urllib.request
from functools import lru_cache
from itertools import product
from pathlib import Path

HERE = Path(__file__).parent
WORDS_DIR = HERE / 'words'
WORD_LISTS = {
    # real words, so we don't get gibberish
    'dictionary.txt': 'https://norvig.com/ngrams/enable1.txt',
    # words sorted by how common they are, so we don't get obscure ones
    'common.txt': 'https://norvig.com/ngrams/count_1w.txt',
    # words to keep away from the kids
    'bad.txt': 'https://raw.githubusercontent.com/LDNOOBW/List-of-Dirty-Naughty-Obscene-and-Otherwise-Bad-Words/master/en',
}


def read_words(path: Path) -> list[str]:
    """First column of each line, upper case"""
    return [line.split()[0].upper() for line in path.read_text().splitlines() if line.strip()]


def download_word_lists():
    WORDS_DIR.mkdir(exist_ok=True)
    for name, url in WORD_LISTS.items():
        if not (WORDS_DIR / name).exists():
            print(f"downloading {name}")
            # The urls are the constants above, never user input
            # nosemgrep: python.lang.security.audit.dynamic-urllib-use-detected.dynamic-urllib-use-detected
            with urllib.request.urlopen(url, timeout=30) as response:
                (WORDS_DIR / name).write_bytes(response.read())


def load_words(max_rank: int, rude: bool = False) -> dict[str, int]:
    """Usable words mapped to their rank, where 0 is the most common word"""
    bad = {line.strip().upper() for line in (WORDS_DIR / 'bad.txt').read_text().splitlines()}
    ranks = {word: rank for rank, word in enumerate(read_words(WORDS_DIR / 'common.txt'))}
    # The dictionary's 2 letter words are mostly junk like AE, the good ones are in extra-words.txt
    words = {
        word: ranks[word] for word in read_words(WORDS_DIR / 'dictionary.txt')
        if len(word) > 2 and ranks.get(word, max_rank) < max_rank
    }
    for word in read_words(HERE / 'extra-words.txt'):
        words[word] = min(ranks.get(word, max_rank), max_rank)
    return {word: rank for word, rank in words.items() if rude or word not in bad}


def block_masks(word: str, blocks: list[list[str]]) -> frozenset[int]:
    """
    Every set of blocks that can spell the word. A set of blocks is stored as an
    int with one bit per block. Empty if the word can't be formed.
    """
    masks = {0}
    for letter in word:
        masks = {
            mask | (1 << i) for mask in masks for i, block in enumerate(blocks)
            if letter in block and not mask & (1 << i)
        }
    return frozenset(masks)


def find_phrases(blocks: list[list[str]], words: list[str], max_words: int,
                 spare: int = 0, start: str = '') -> set[tuple[str, ...]]:
    """
    All the word combinations that use up the blocks, ignoring word order.

    Args:
        blocks: The blocks, each one a list of the letters on it.
        words: Words that may be used. Unformable ones are ignored.
        max_words: Most words in a phrase, including the ones in start.
        spare: How many blocks may be left over.
        start: Space separated words that every phrase must include.
    """
    # Words that fit the exact same sets of blocks (like anagrams) are interchangeable,
    # so search with groups of words and only swap in the real words at the end
    groups: dict[frozenset[int], list[str]] = {}
    for word in words:
        masks = block_masks(word, blocks)
        if masks:
            groups.setdefault(masks, []).append(word)
    group_words = list(groups.values())
    groups_by_mask: dict[int, list[int]] = {}
    for group, masks in enumerate(groups):
        for mask in masks:
            groups_by_mask.setdefault(mask, []).append(group)

    @lru_cache(maxsize=None)
    def fill(left: int, words_left: int, spare_left: int) -> set[tuple[int, ...]]:
        """Every way to use up the blocks that are left"""
        if left.bit_count() <= spare_left:
            found = {()}
        else:
            found = set()
        if not left or not words_left:
            return found
        # Some word has to use the first block, unless it's a spare. Always filling the
        # first block means we don't try the same words again in a different order
        first = left & -left
        rest = left ^ first
        if spare_left:
            found |= fill(rest, words_left, spare_left - 1)
        others = rest
        while True:
            mask = others | first
            if mask in groups_by_mask:
                for tail in fill(left ^ mask, words_left - 1, spare_left):
                    for group in groups_by_mask[mask]:
                        found.add(tuple(sorted((group, *tail))))
            if not others:
                return found
            others = (others - 1) & rest

    start_words = start.upper().split()
    all_blocks = (1 << len(blocks)) - 1
    found = set()
    for mask in block_masks(''.join(start_words), blocks):
        found |= fill(all_blocks ^ mask, max_words - len(start_words), spare)

    phrases = set()
    for phrase_groups in found:
        for phrase in product(*(group_words[group] for group in phrase_groups)):
            phrases.add((*start_words, *sorted(phrase)))
    return phrases


def main():
    parser = argparse.ArgumentParser(description="Find phrases to spell with the Christmas blocks")
    parser.add_argument('--with', dest='start', default='', metavar='WORDS', help="words every phrase must include")
    parser.add_argument('--max-words', type=int, default=3)
    parser.add_argument('--min-length', type=int, default=1, help="skip words shorter than this")
    parser.add_argument('--max-rank', type=int, default=20000, help="only use this many of the most common words")
    parser.add_argument('--spare', type=int, default=0, help="how many blocks may be left over")
    parser.add_argument('--rude', action='store_true', help="allow bad words, not for the kids")
    parser.add_argument('--out', default=HERE / 'phrase-list.txt')
    args = parser.parse_args()

    blocks = json.loads((HERE / 'blocks.json').read_text())['blocks']
    if not block_masks(args.start.upper().replace(' ', ''), blocks):
        parser.error(f"the blocks can't spell {args.start}")
    if len(args.start.split()) > args.max_words:
        parser.error("--with has more words than --max-words")

    download_word_lists()
    start_time = time.time()
    ranks = load_words(args.max_rank, args.rude)
    words = [word for word in ranks if len(word) >= args.min_length and block_masks(word, blocks)]
    print(f"{len(words)} words can be formed")
    (HERE / 'formable-words.txt').write_text('\n'.join(sorted(words, key=ranks.get)) + '\n')

    phrases = find_phrases(blocks, words, args.max_words, args.spare, args.start)

    # Fewer and more common words first, they read the most like real phrases
    difficulty = {word: math.log(rank + 100) for word, rank in ranks.items()}
    ordered = sorted(phrases, key=lambda phrase: (sum(difficulty.get(word, 0) for word in phrase), phrase))
    with open(args.out, 'w') as f:
        f.writelines(' '.join(phrase) + '\n' for phrase in ordered)
    print(f"Wrote {len(ordered)} phrases to {args.out} in {time.time() - start_time:.1f}s")


if __name__ == '__main__':
    main()
