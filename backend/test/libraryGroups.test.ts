import assert from "node:assert/strict";
import test from "node:test";
import { libraryGroups } from "../src/integrations/libraryGroups.js";

test("genre shelves normalize aliases, case and whitespace without inferring animation from an audience rating", () => {
  assert.deepEqual(libraryGroups({ genres: ["  dRaMa ", "ДРАМА", "  Science   Fiction ", "", "фантастика"] }),
    { genres: ["Драма", "Фантастика"], animationKind: null });
  assert.deepEqual(libraryGroups({ genres: ["Kids"], tags: ["18+"], countries: ["Japan"] }),
    { genres: ["Детский"], animationKind: null });
  assert.deepEqual(libraryGroups({ genres: ["adult animation"], tags: ["adult"], countries: ["USA"] }),
    { genres: ["Анимация для взрослых"], animationKind: "animation" });
  assert.deepEqual(libraryGroups({}), { genres: [], animationKind: null });
});

test("anime accepts explicit metadata or animation with Japanese origin or original language", () => {
  assert.deepEqual(libraryGroups({ tags: ["  АНИМЕ "] }), { genres: [], animationKind: "anime" });
  assert.equal(libraryGroups({ genres: ["Anime"] }).animationKind, "anime");
  assert.deepEqual(libraryGroups({ genres: ["Animation", "мультфильм"], countries: ["Tokyo, Japan"] }),
    { genres: ["Мультфильм"], animationKind: "anime" });
  assert.equal(libraryGroups({ genres: ["Мультсериал"] }, { originalLanguage: "ja-JP" }).animationKind, "anime");
  assert.equal(libraryGroups({ genres: ["Animation"] }, { countries: ["JP"] }).animationKind, "anime");
  assert.deepEqual(libraryGroups({ genres: [" "] }, { genres: ["анимация"] }),
    { genres: ["Мультфильм"], animationKind: "animation" });
  assert.equal(libraryGroups({ genres: ["Drama"], tags: ["live-action anime adaptation"] },
    { countries: ["JP"], originalLanguage: "ja" }).animationKind, null);
});
