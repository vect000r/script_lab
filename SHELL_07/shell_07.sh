#!/bin/bash
set -u

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'
ERRORS=0
TOTAL=0

echo -e "${BLUE}=== URUCHAMIANIE TESTÓW DLA watcher ===${NC}\n"

if [ ! -x "./watcher" ]; then
	echo -e "${RED}[BŁĄD] ./watcher nie istnieje lub nie ma praw wykonywalności!${NC}"
	exit 1
fi

for tool in inotifywait setsid md5sum od; do
	if ! command -v "$tool" >/dev/null 2>&1; then
		echo -e "${RED}[BŁĄD] brak programu $tool${NC}"
		exit 1
	fi
done

WATCHER="$(pwd)/watcher"
BASE=$(mktemp -d)

cleanup() {
	rm -rf -- "$BASE"
}

trap cleanup EXIT

hexname() {
	printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n'
}

line_for() {
	local sum
	sum=$(printf '%s' "$2" | md5sum)
	printf '%s\t%s\t%s\n' "$(hexname "$1")" "$(printf '%s' "$2" | wc -c)" "${sum:0:32}"
}

run_case() {
	local name=$1 count=$2 expected=$3 actions=$4
	local case_dir pid rc i problems=

	case_dir="$BASE/case$((TOTAL + 1))"
	mkdir -p -- "$case_dir/watched" "$case_dir/outside"
	cd "$case_dir" || return

	[ -n "${PREPARE-}" ] && eval "$PREPARE"

	setsid "$WATCHER" watched "$count" > actual.out 2> actual.err &
	pid=$!

	sleep 0.5
	eval "$actions"

	for i in $(seq 20); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
	if kill -0 "$pid" 2>/dev/null; then
		problems+="program się nie zakończył; "
		kill -- -"$pid" 2>/dev/null
	fi
	sleep 0.1
	if kill -0 -- -"$pid" 2>/dev/null; then
		problems+="pozostały procesy potomne; "
		kill -- -"$pid" 2>/dev/null
	fi

	rc=0; wait "$pid" || rc=$?

	local actual
	actual=$({ sort actual.out; echo "exit=$rc"; })
	expected=$(printf '%s' "$expected" | sort; echo "exit=${EXPECTED_RC:-0}")

	TOTAL=$((TOTAL + 1))
	if [ "$actual" = "$expected" ] && [ -z "$problems" ]; then
		echo -e "${GREEN}[PASS] $name${NC}"
	else
		echo -e "${RED}[FAIL] $name ${problems}${NC}"
		diff -u <(printf '%s\n' "$expected") <(printf '%s\n' "$actual")
		echo "stderr:"
		cat actual.err
		ERRORS=$((ERRORS + 1))
	fi
	echo ""
	cd "$BASE" || exit 1
	unset PREPARE EXPECTED_RC
}

echo -e "${BLUE}Test 1: przykład z treści zadania${NC}"
run_case "Test 1 (close_write, spacje, mv spoza katalogu)" 3 \
"612e747874	3	900150983cd24fb0d6963f7d28e17f72
706c696b207a6520737061636a616d692e747874	5	5d41402abc4b2a76b9719d911017c592
66696e616c2e747874	3	d16fb36f0911f878998c136191af705e
" '
printf "abc" > watched/a.txt
printf "hello" > "watched/plik ze spacjami.txt"
tmp=$(mktemp outside/tmp.XXXXXX)
printf "xyz" > "$tmp"
mv "$tmp" watched/final.txt
'

echo -e "${BLUE}Test 2: ta sama treść nie daje nowej linii${NC}"
run_case "Test 2 (powtórny zapis tej samej treści)" 2 \
"612e747874	3	900150983cd24fb0d6963f7d28e17f72
612e747874	4	e2fc714c4727ee9395f324cd2e7f331f
" '
printf "abc" > watched/a.txt; sleep 0.15
printf "abc" > watched/a.txt; sleep 0.15
printf "abcd" > watched/a.txt
'

echo -e "${BLUE}Test 3: usunięcie obserwowanego katalogu${NC}"
EXPECTED_RC=2
run_case "Test 3 (rm -rf DIR => kod 2)" 10 \
"612e747874	3	900150983cd24fb0d6963f7d28e17f72
" '
printf "abc" > watched/a.txt
sleep 0.5
rm -rf watched
'

echo -e "${BLUE}Test 4: nietypowe nazwy plików${NC}"
NAMES=(' lead and trail ' "it's" '"x"' ';rm' '(*)' '[x]' '-leading-dash' 'zażółć' 'a|b\c,d' 'DELETE_SELF' "$(printf 'x%.0s' {1..40})" )
EXP=
ACT=
for n in "${NAMES[@]}"; do
	EXP+=$(line_for "$n" "tresc $n")$'\n'
	q=$(printf '%q' "$n")
	ACT+="printf '%s' $(printf '%q' "tresc $n") > watched/$q"$'\n'
done
run_case "Test 4 (spacje, apostrofy, |, \\, [], *, -, UTF-8, DELETE_SELF, długa nazwa)" "${#NAMES[@]}" "$EXP" "$ACT"

echo -e "${BLUE}Test 5: katalogi i pliki w podkatalogach nie są raportowane${NC}"
run_case "Test 5 (podkatalogi pomijane)" 1 \
"$(line_for b.txt b)
" '
mkdir watched/sub
printf "x" > watched/sub/inner.txt
mkdir outside/dir
mv outside/dir watched/moved_dir
sleep 0.15
printf "b" > watched/b.txt
'

echo -e "${BLUE}Test 6: plik istniejący przed startem${NC}"
PREPARE='printf "stare" > watched/old.txt; printf "nietkniety" > watched/untouched.txt'
run_case "Test 6 (pierwsze zdarzenie zawsze daje linię)" 1 \
"$(line_for old.txt stare)
" '
printf "stare" > watched/old.txt
'

echo -e "${BLUE}Test 7: plik o nazwie DELETE_SELF nie kończy programu${NC}"
run_case "Test 7 (DELETE_SELF jako nazwa pliku)" 2 \
"$(line_for DELETE_SELF a)
$(line_for z b)
" '
printf "a" > watched/DELETE_SELF
sleep 0.15
printf "b" > watched/z
'

echo -e "${BLUE}Test 8: mv nadpisujący plik tą samą treścią${NC}"
run_case "Test 8 (moved_to z tą samą treścią pominięty)" 2 \
"$(line_for f.txt abc)
$(line_for f.txt xyz)
" '
printf "abc" > watched/f.txt; sleep 0.15
tmp=$(mktemp outside/tmp.XXXXXX); printf "abc" > "$tmp"; mv "$tmp" watched/f.txt; sleep 0.15
tmp=$(mktemp outside/tmp.XXXXXX); printf "xyz" > "$tmp"; mv "$tmp" watched/f.txt
'

echo -e "${BLUE}Test 9: COUNT = 0${NC}"
run_case "Test 9 (COUNT=0 kończy od razu)" 0 "" '
printf "abc" > watched/a.txt
'

echo -e "${BLUE}Test 10: usunięcie katalogu przed pierwszą linią${NC}"
EXPECTED_RC=2
run_case "Test 10 (rm -rf bez raportu)" 3 "" '
rm -rf watched
'

echo -e "${BLUE}Testy 11-14: błędne wywołania${NC}"
mkdir -p "$BASE/errdir"
error_case() {
	local name=$1 out rc
	shift
	out=$("$WATCHER" "$@" 2>/dev/null)
	rc=$?
	TOTAL=$((TOTAL + 1))
	if [ "$rc" -eq 1 ] && [ -z "$out" ]; then
		echo -e "${GREEN}[PASS] $name${NC}"
	else
		echo -e "${RED}[FAIL] $name: kod=$rc stdout='$out'${NC}"
		ERRORS=$((ERRORS + 1))
	fi
	echo ""
}
error_case "Test 11 (brak argumentów)"
error_case "Test 12 (DIR nie jest katalogiem)" "$BASE/nie_ma" 1
error_case "Test 13 (COUNT nie jest liczbą)" "$BASE/errdir" abc
error_case "Test 14 (ujemny COUNT)" "$BASE/errdir" -1

if [ $ERRORS -eq 0 ]; then
	echo -e "${GREEN}=========================================${NC}"
	echo -e "${GREEN} WSZYSTKIE TESTY ZALICZONE! ($TOTAL/$TOTAL) ${NC}"
	echo -e "${GREEN}=========================================${NC}"
	exit 0
else
	echo -e "${RED}=========================================${NC}"
	echo -e "${RED} LICZBA BŁĘDÓW: $ERRORS / $TOTAL ${NC}"
	echo -e "${RED}=========================================${NC}"
	exit 1
fi
