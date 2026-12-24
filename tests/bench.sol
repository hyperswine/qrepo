profile sol, effects.

# tests/bench.sol -- Measure warm native `qr` commands on fresh disposable
# repositories. Ported from the former bench.py.
#
# Usage:
#   fpr sol tests/bench.sol [COUNT ...]
#   QR=/path/to/qr fpr sol tests/bench.sol

H = use "harness".

upto n = if n <= 0 then [] else List.range 0 (n - 1).

pad5 n =
  s = str n;
  k = String.len s;
  if k >= 5 then s else String.slice "00000" 0 (5 - k) + s.

# Build a 4096-byte payload matching `tests/bench.py`: (f"file {i}\n" * 600)[:4096].
# Doubling 10 times produces >= 1024 * 7 = 7168 bytes, always covering 4096.
payloadFor i =
  grown = List.fold (fn acc _ -> if String.len acc >= 4096 then acc else acc + acc) "file {i}\n" (upto 10);
  String.slice grown 0 4096.

insertSorted : Int -> (xs : List Int | measure xs) -> List Int.
insertSorted x xs = case xs of
    [] -> [x]
  | y :: ys -> if x <= y then x :: y :: ys else y :: insertSorted x ys.

sortInts : (xs : List Int | measure xs) -> List Int.
sortInts xs = case xs of
    [] -> []
  | y :: ys -> insertSorted y (sortInts ys).

medianUs xs =
  sorted = sortInts xs;
  n = List.len sorted;
  sorted ! (n / 2).

formatSec us = str (F64.ofInt us / 1000000.0).

# Inferred contracts (Proposal A): requires H.QrBin, H.Repo, and H.Process.
runInRepo argv = H.qrTimed (get H.Repo) argv.

populateFiles count =
  root = get H.Repo;
  List.each (fn i -> writeNow "{root}/{pad5 i}.txt" (payloadFor i)) (upto count).

benchOne count =
  case with managed (H.managedTempDir "qrepo-native-bench") as H.Repo in {
    stage "Benchmark" {
      initUs = runInRepo ["init"];
      _ = populateFiles count;
      commitUs = runInRepo ["commit", "benchmark"];
      samples = List.map (fn _ -> runInRepo ["status"]) (upto 5);
      med = medianUs samples;
      samplesJson = strJoin ", " (List.map formatSec samples);
      "  \{\n"
        + "    \"files\": {count},\n"
        + "    \"bytes_per_file\": 4096,\n"
        + "    \"init_s\": {formatSec initUs},\n"
        + "    \"commit_s\": {formatSec commitUs},\n"
        + "    \"status_median_s\": {formatSec med},\n"
        + "    \"status_samples_s\": [{samplesJson}]\n"
        + "  \}"
    }
  } of
    Ok entry -> entry
  | Err why -> error "benchmark ({count} files): {why}".

parseCounts argv =
  if List.len argv == 0 then [1, 100, 1000]
  else List.map parseInt argv.

>!
  qr = H.defaultQr Unit;
  counts = parseCounts (args Unit);
  entries =
    with qr as H.QrBin in
      handle H.Process.run spec -> H.liveProcess spec in {
        List.map benchOne counts
      };
  print "[\n{strJoin ",\n" entries}\n]".
