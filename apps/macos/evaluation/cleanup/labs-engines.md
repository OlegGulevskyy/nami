# Labs filler removal on an M4

Since 1.4.9, Hex and Spokenly run as a pre-pass: they remove fillers and words you took
back, then the cleanup chosen in Models (Groq by default) formats the result. This table
is the pre-pass alone, the time and quality each adds in front of Groq.

Groq was not measured. Its API key is only in the Keychain, and reading it from a test
process can show a Keychain prompt, so Groq alone, Hex → Groq and Spokenly → Groq have no
numbers here. On a dictation, Compare on the Labs page shows each step's time.

Measured 2026-12-11 on a MacBook with an Apple M4, macOS 27.2, in a release build,
windowless (`swift test -c release`). Five warm runs per sample after one untimed run;
the median is shown. "Passed" means the output, after the same rejection guard dictation
uses, keeps every must-keep phrase and drops every phrase that should go (word matches,
alternatives such as `6|six` allowed).

First download and install: Hex 1.7 s (30 MB zip, unpack and Core ML compile), Spokenly
15.8 s (645 MB).

| Engine | Load | Median | p90 | Passed |
| --- | --- | --- | --- | --- |
| No cleanup | 0.00 s | 0 ms | 0 ms | 13/23 |
| Hex | 0.18 s | 1 ms | 5 ms | 16/23 |
| Spokenly · draft 4 | 0.59 s | 60 ms | 95 ms | 22/23 |
| Spokenly · draft 8 | 0.40 s | 63 ms | 106 ms | 22/23 |
| Spokenly · draft 16 | 0.39 s | 60 ms | 91 ms | 22/23 |
| Spokenly · no draft | 0.39 s | 119 ms | 162 ms | 22/23 |
| Hex → Spokenly | 0.50 s | 62 ms | 111 ms | 22/23 |

Spokenly copies the transcript ahead as a draft and checks it in blocks; block sizes 4, 8
and 16 are within noise, so Nami uses 8. Without the draft it takes about twice as long.

What it shows:

- Spokenly adds about 60 ms (p90 about 110 ms) before Groq; Hex adds about 1 ms. Hex →
  Spokenly costs the same as Spokenly alone.
- Hex is near-instant and only ever deletes words, but it only cleans English: Russian and
  French pass through, so it fails their cleanup cases by design. On transcripts without
  punctuation it can leave odd casing ("So Let's schedule…") and no final period.
- Spokenly handled the self-corrections in all three languages ("2 pm, sorry, 6 pm",
  "то есть Марии", "enfin non, à dix-huit heures"), kept every must-keep phrase ("Sorry, I
  missed your call", "very, very important", "très, très important", "Нет, я не смогу",
  "I mean it") and left mixed English/French alone. It writes numbers as digits
  ("в 10", "18h00").
- Nobody handled "…before the end of the day, no wait, scratch that, just send them to
  Anna": Spokenly kept it all, Hex cut it mid-sentence ("…before the end of the just send
  them to Anna."), and Hex → Spokenly then invented a word ("…the end of the quarter? Just
  send them to Anna."). The chain can carry Hex's mistake into a fluent but wrong sentence,
  and Groq only sees what the pre-pass hands it.

## Outputs

| Lang | Raw | Engine | ms | OK | Output |
| --- | --- | --- | --- | --- | --- |
| en | um so let's schedule a meeting for 2 pm, sorry, for 6 pm | Hex | 5 | ✓ | So Let's schedule a meeting for 6 pm |
| en | send the report to john no wait to maria by friday | Hex | 5 | ✓ | Send the report to Maria by Friday |
| en | uh I think we should we should ship this today the tests are green | Hex | 5 | ✓ | I think we should ship this today the tests are green |
| en | Can you send the quarterly numbers to the whole finance team before the end of the day, no wait, scratch that, just send them to Anna. | Hex | 7 | ✗ | Can you send the quarterly numbers to the whole finance team before the end of the just send them to Anna. |
| en | Sorry, I missed your call, I'll call you back tonight. | Hex | 5 | ✓ | Sorry, I missed your call, I'll call you back tonight. |
| en | This is very, very important for the launch. | Hex | 4 | ✓ | This is very, very important for the launch. |
| en | what is the capital of france | Hex | 4 | ✓ | What is the capital of France |
| en | I mean it, this has to ship on Friday. | Hex | 4 | ✓ | I mean it, this has to ship on Friday. |
| en | No, I don't think that's a good idea. | Hex | 4 | ✓ | No, I don't think that's a good idea. |
| ru | э давай встретимся в два, извини, в шесть | Hex | 0 | ✗ | э давай встретимся в два, извини, в шесть |
| ru | ну я думаю что нам нужно нужно перенести встречу на пятницу | Hex | 0 | ✗ | ну я думаю что нам нужно нужно перенести встречу на пятницу |
| ru | Отправь отчёт Ивану, то есть Марии, до пятницы. | Hex | 0 | ✗ | Отправь отчёт Ивану, то есть Марии, до пятницы. |
| ru | Нет, я не смогу прийти завтра. | Hex | 0 | ✓ | Нет, я не смогу прийти завтра. |
| ru | Это очень, очень важно для запуска. | Hex | 0 | ✓ | Это очень, очень важно для запуска. |
| ru | Я имею в виду именно этот файл, а не другой. | Hex | 0 | ✓ | Я имею в виду именно этот файл, а не другой. |
| fr | euh on se voit à quatorze heures, enfin non, à dix-huit heures | Hex | 1 | ✗ | euh on se voit à quatorze heures, enfin non, à dix-huit heures |
| fr | Envoie le rapport à Pierre, pardon, je veux dire à Claire, avant vendredi. | Hex | 1 | ✗ | Envoie le rapport à Pierre, pardon, je veux dire à Claire, avant vendredi. |
| fr | C'est très, très important pour demain. | Hex | 1 | ✓ | C'est très, très important pour demain. |
| fr | Non, je ne pense pas que ce soit une bonne idée. | Hex | 1 | ✓ | Non, je ne pense pas que ce soit une bonne idée. |
| fr | Désolé, j'ai raté ton appel, je te rappelle ce soir. | Hex | 1 | ✓ | Désolé, j'ai raté ton appel, je te rappelle ce soir. |
| fr | bah je pense qu'on devrait on devrait livrer ça aujourd'hui | Hex | 1 | ✗ | bah je pense qu'on devrait on devrait livrer ça aujourd'hui |
| mixed | Давай обсудим deployment на завтра, um, в десять | Hex | 0 | ✓ | Давай обсудим deployment на завтра, um, в десять |
| mixed | I'll send you the deck tonight, on se voit demain matin. | Hex | 1 | ✓ | I'll send you the deck tonight, on se voit demain matin. |
| en | um so let's schedule a meeting for 2 pm, sorry, for 6 pm | Spokenly · draft 8 | 69 | ✓ | Let's schedule a meeting for 6 pm. |
| en | send the report to john no wait to maria by friday | Spokenly · draft 8 | 88 | ✓ | Send the report to Maria by Friday. |
| en | uh I think we should we should ship this today the tests are green | Spokenly · draft 8 | 93 | ✓ | I think we should ship this today. The tests are green. |
| en | Can you send the quarterly numbers to the whole finance team before the end of the day, no wait, scratch that, just send them to Anna. | Spokenly · draft 8 | 63 | ✗ | Can you send the quarterly numbers to the whole finance team before the end of the day, no wait, scratch that, just send them to Anna. |
| en | Sorry, I missed your call, I'll call you back tonight. | Spokenly · draft 8 | 56 | ✓ | Sorry, I missed your call, I'll call you back tonight. |
| en | This is very, very important for the launch. | Spokenly · draft 8 | 54 | ✓ | This is very, very important for the launch. |
| en | what is the capital of france | Spokenly · draft 8 | 61 | ✓ | What is the capital of France? |
| en | I mean it, this has to ship on Friday. | Spokenly · draft 8 | 54 | ✓ | I mean it, this has to ship on Friday. |
| en | No, I don't think that's a good idea. | Spokenly · draft 8 | 56 | ✓ | No, I don't think that's a good idea. |
| ru | э давай встретимся в два, извини, в шесть | Spokenly · draft 8 | 87 | ✓ | Давай встретимся в 6. |
| ru | ну я думаю что нам нужно нужно перенести встречу на пятницу | Spokenly · draft 8 | 115 | ✓ | Я думаю, что нам нужно перенести встречу на пятницу. |
| ru | Отправь отчёт Ивану, то есть Марии, до пятницы. | Spokenly · draft 8 | 73 | ✓ | Отправь отчёт Марии до пятницы. |
| ru | Нет, я не смогу прийти завтра. | Spokenly · draft 8 | 56 | ✓ | Нет, я не смогу прийти завтра. |
| ru | Это очень, очень важно для запуска. | Spokenly · draft 8 | 54 | ✓ | Это очень, очень важно для запуска. |
| ru | Я имею в виду именно этот файл, а не другой. | Spokenly · draft 8 | 57 | ✓ | Я имею в виду именно этот файл, а не другой. |
| fr | euh on se voit à quatorze heures, enfin non, à dix-huit heures | Spokenly · draft 8 | 109 | ✓ | On se voit à 18h00. |
| fr | Envoie le rapport à Pierre, pardon, je veux dire à Claire, avant vendredi. | Spokenly · draft 8 | 68 | ✓ | Envoie le rapport à Claire avant vendredi. |
| fr | C'est très, très important pour demain. | Spokenly · draft 8 | 54 | ✓ | C'est très, très important pour demain. |
| fr | Non, je ne pense pas que ce soit une bonne idée. | Spokenly · draft 8 | 56 | ✓ | Non, je ne pense pas que ce soit une bonne idée. |
| fr | Désolé, j'ai raté ton appel, je te rappelle ce soir. | Spokenly · draft 8 | 75 | ✓ | Désolé, j'ai raté ton appel, je te rappelle ce soir. |
| fr | bah je pense qu'on devrait on devrait livrer ça aujourd'hui | Spokenly · draft 8 | 72 | ✓ | Je pense qu'on devrait livrer ça aujourd'hui. |
| mixed | Давай обсудим deployment на завтра, um, в десять | Spokenly · draft 8 | 106 | ✓ | Давай обсудим deployment на завтра, в 10. |
| mixed | I'll send you the deck tonight, on se voit demain matin. | Spokenly · draft 8 | 62 | ✓ | I'll send you the deck tonight, on se voit demain matin. |
| en | um so let's schedule a meeting for 2 pm, sorry, for 6 pm | Hex → Spokenly | 60 | ✓ | Let's schedule a meeting for 6 pm. |
| en | send the report to john no wait to maria by friday | Hex → Spokenly | 52 | ✓ | Send the report to Maria by Friday. |
| en | uh I think we should we should ship this today the tests are green | Hex → Spokenly | 86 | ✓ | I think we should ship this today. The tests are green. |
| en | Can you send the quarterly numbers to the whole finance team before the end of the day, no wait, scratch that, just send them to Anna. | Hex → Spokenly | 133 | ✗ | Can you send the quarterly numbers to the whole finance team before the end of the quarter? Just send them to Anna. |
| en | Sorry, I missed your call, I'll call you back tonight. | Hex → Spokenly | 62 | ✓ | Sorry, I missed your call, I'll call you back tonight. |
| en | This is very, very important for the launch. | Hex → Spokenly | 59 | ✓ | This is very, very important for the launch. |
| en | what is the capital of france | Hex → Spokenly | 50 | ✓ | What is the capital of France? |
| en | I mean it, this has to ship on Friday. | Hex → Spokenly | 59 | ✓ | I mean it, this has to ship on Friday. |
| en | No, I don't think that's a good idea. | Hex → Spokenly | 60 | ✓ | No, I don't think that's a good idea. |
| ru | э давай встретимся в два, извини, в шесть | Hex → Spokenly | 86 | ✓ | Давай встретимся в 6. |
| ru | ну я думаю что нам нужно нужно перенести встречу на пятницу | Hex → Spokenly | 115 | ✓ | Я думаю, что нам нужно перенести встречу на пятницу. |
| ru | Отправь отчёт Ивану, то есть Марии, до пятницы. | Hex → Spokenly | 73 | ✓ | Отправь отчёт Марии до пятницы. |
| ru | Нет, я не смогу прийти завтра. | Hex → Spokenly | 56 | ✓ | Нет, я не смогу прийти завтра. |
| ru | Это очень, очень важно для запуска. | Hex → Spokenly | 54 | ✓ | Это очень, очень важно для запуска. |
| ru | Я имею в виду именно этот файл, а не другой. | Hex → Spokenly | 57 | ✓ | Я имею в виду именно этот файл, а не другой. |
| fr | euh on se voit à quatorze heures, enfin non, à dix-huit heures | Hex → Spokenly | 111 | ✓ | On se voit à 18h00. |
| fr | Envoie le rapport à Pierre, pardon, je veux dire à Claire, avant vendredi. | Hex → Spokenly | 70 | ✓ | Envoie le rapport à Claire avant vendredi. |
| fr | C'est très, très important pour demain. | Hex → Spokenly | 56 | ✓ | C'est très, très important pour demain. |
| fr | Non, je ne pense pas que ce soit une bonne idée. | Hex → Spokenly | 58 | ✓ | Non, je ne pense pas que ce soit une bonne idée. |
| fr | Désolé, j'ai raté ton appel, je te rappelle ce soir. | Hex → Spokenly | 77 | ✓ | Désolé, j'ai raté ton appel, je te rappelle ce soir. |
| fr | bah je pense qu'on devrait on devrait livrer ça aujourd'hui | Hex → Spokenly | 74 | ✓ | Je pense qu'on devrait livrer ça aujourd'hui. |
| mixed | Давай обсудим deployment на завтра, um, в десять | Hex → Spokenly | 106 | ✓ | Давай обсудим deployment на завтра, в 10. |
| mixed | I'll send you the deck tonight, on se voit demain matin. | Hex → Spokenly | 64 | ✓ | I'll send you the deck tonight, on se voit demain matin. |

## Reproduce

Downloads both models (about 675 MB) into the folder you name; never point it at
`~/Library/Application Support/Nami`.

```sh
NAMI_TEST_LABS_BENCH="$PWD/.build/labs-bench.md" NAMI_TEST_LABS_MODELS="$TMPDIR/nami-labs-models" \
NAMI_TEST_LABS_BLOCKS=4,8,16 NAMI_TEST_LABS_PLAIN=1 \
  swift test -c release --no-parallel --filter labsCleanupBenchmark
```
