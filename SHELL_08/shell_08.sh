#!/bin/bash
set -u

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'
ERRORS=0
TOTAL=0

echo -e "${BLUE}=== URUCHAMIANIE TESTÓW DLA queue-counter ===${NC}\n"

if [ ! -x "./queue-counter" ]; then
	echo -e "${RED}[BŁĄD] ./queue-counter nie istnieje lub nie ma praw wykonywalności!${NC}"
	exit 1
fi

for tool in flock setsid mkfifo seq sort awk; do
	if ! command -v "$tool" >/dev/null 2>&1; then
		echo -e "${RED}[BŁĄD] brak programu $tool${NC}"
		exit 1
	fi
done

PROG="$(pwd)/queue-counter"
BASE=$(mktemp -d)
TIMEOUT_TICKS=600 # 600 * 0.1 s = 60 s

cleanup() {
	rm -rf -- "$BASE"
}

trap cleanup EXIT

# ---------------------------------------------------------------------------
# Pliki operacji
# ---------------------------------------------------------------------------

write_op_sum() { # $1 = plik, $2 = sleep
	cat > "$1" <<EOF
calculate_counter() {
    local old="\$1"
    local value="\$2"

    sleep $2
    printf '%s\n' "\$((old + value))"
}
EOF
}

write_op_max() {
	cat > "$1" <<'EOF'
calculate_counter() {
    local old="$1"
    local value="$2"

    sleep 0.02
    if (( old > value )); then
        printf '%s\n' "$old"
    else
        printf '%s\n' "$value"
    fi
}
EOF
}

# ---------------------------------------------------------------------------
# Infrastruktura przypadków
# ---------------------------------------------------------------------------

PID=
RC=
PROBLEMS=

new_case() {
	CASE_DIR="$BASE/case$((TOTAL + 1))"
	mkdir -p -- "$CASE_DIR"
	cd "$CASE_DIR" || exit 1
	PROBLEMS=
	PID=
	RC=
}

problem() {
	PROBLEMS+="  - $1"$'\n'
}

# Uruchomienie w osobnej sesji/grupie procesów (PID == PGID).
launch() {
	setsid "$PROG" "$@" > actual.out 2> actual.err &
	PID=$!
}

# Czeka na zakończenie (max 60 s), sprawdza osierocone procesy, FIFO, stdout.
finish() {
	local i
	for ((i = 0; i < TIMEOUT_TICKS; i++)); do
		kill -0 "$PID" 2>/dev/null || break
		sleep 0.1
	done
	if kill -0 "$PID" 2>/dev/null; then
		problem "program się nie zakończył w ciągu 60 s"
		kill -KILL -- -"$PID" 2>/dev/null
	fi

	RC=0
	wait "$PID" || RC=$?

	# Chwila na zakończenie ewentualnych procesów kończących sekcję krytyczną.
	for ((i = 0; i < 10; i++)); do
		kill -0 -- -"$PID" 2>/dev/null || break
		sleep 0.1
	done
	if kill -0 -- -"$PID" 2>/dev/null; then
		problem "pozostały działające procesy potomne"
		kill -KILL -- -"$PID" 2>/dev/null
	fi

	common_checks
}

common_checks() {
	if [ -s actual.out ]; then
		problem "program wypisał coś na stdout: $(head -c 200 actual.out)"
	fi
	local fifos tmps
	fifos=$(find . -type p)
	if [ -n "$fifos" ]; then
		problem "pozostało FIFO: $(printf '%s' "$fifos" | tr '\n' ' ')"
	fi
	tmps=$(find . -name '*.tmp.*')
	if [ -n "$tmps" ]; then
		problem "pozostały pliki tymczasowe licznika: $(printf '%s' "$tmps" | tr '\n' ' ')"
	fi
}

expect_rc() {
	if [ "$RC" != "$1" ]; then
		problem "kod wyjścia $RC, oczekiwano $1"
	fi
}

# Plik licznika musi zawierać dokładnie "<liczba>\n".
expect_counter() { # $1 = plik, $2 = oczekiwana liczba
	if [ ! -f "$1" ]; then
		problem "brak pliku licznika $1"
		return
	fi
	local want got
	want=$(printf '%s\n' "$2" | od -An -c)
	got=$(od -An -c < "$1")
	if [ "$want" != "$got" ]; then
		problem "licznik: oczekiwano '$2\\n', jest: $(od -An -c < "$1" | tr -s ' ' | head -c 200)"
	fi
}

expect_counter_well_formed() { # $1 = plik
	local content
	if [ ! -f "$1" ]; then
		return
	fi
	content=$(od -An -c < "$1" | tr -d ' \n')
	if ! [[ $content =~ ^-?[0-9]+\\n$ ]]; then
		problem "licznik ma niepoprawny format: $content"
	fi
}

# Spójność logu.
# $1 = log, $2 = plik TASKS, $3 = plik operacji (czysty, bez efektów ubocznych),
# $4 = liczba workerów
check_log() {
	local log=$1 tasks=$2 op=$3 workers=$4 n bad

	if [ ! -f "$log" ]; then
		problem "brak pliku logu $log"
		return
	fi

	n=$(grep -c . "$tasks")
	if [ "$(wc -l < "$log")" -ne "$n" ]; then
		problem "log ma $(wc -l < "$log") linii, oczekiwano $n"
	fi

	bad=$(awk -F'\t' 'NF != 5 { print NR ": " $0; next }
		{ for (i = 1; i <= 5; i++) if ($i !~ /^-?[0-9]+$/) { print NR ": " $0; next } }' "$log")
	if [ -n "$bad" ]; then
		problem "niepoprawne linie logu (oczekiwano PID<TAB>ID<TAB>VALUE<TAB>OLD<TAB>NEW): $(printf '%s' "$bad" | head -3 | tr '\n' '|')"
		return
	fi

	if [ "$(cut -f2 "$log" | sort -n)" != "$(seq 1 "$n" 2>/dev/null)" ]; then
		problem "TASK_ID w logu to nie dokładnie 1..$n"
	fi

	if [ "$(cut -f3 "$log" | sort -n)" != "$(grep . "$tasks" | sort -n)" ]; then
		problem "wartości VALUE w logu nie odpowiadają zadaniom z TASKS"
	fi

	if cut -f1 "$log" | grep -qx "$PID"; then
		problem "PID w logu to PID procesu głównego (użyj \$BASHPID zamiast \$\$)"
	fi

	if [ "$(cut -f1 "$log" | sort -u | wc -l)" -gt "$workers" ]; then
		problem "w logu więcej różnych PID-ów niż workerów"
	fi

	bad=$(
		# shellcheck disable=SC1090
		case $op in */*) source "$op" ;; *) source "./$op" ;; esac
		sleep() { :; }
		while IFS=$'\t' read -r _ id value old new; do
			r=$(calculate_counter "$old" "$value")
			[ "$r" = "$new" ] || printf 'zadanie %s: calculate_counter %s %s = %s, w logu %s\n' "$id" "$old" "$value" "$r" "$new"
		done < "$log"
	)
	if [ -n "$bad" ]; then
		problem "NEW != calculate_counter OLD VALUE: $(printf '%s' "$bad" | head -3 | tr '\n' '|')"
	fi
}

# Łańcuch aktualizacji: multizbiór {OLD} + {końcowa} == {początkowa} + {NEW}.
# Wykrywa utracone aktualizacje (dwa procesy czytające tę samą starą wartość).
# $1 = początkowa, $2 = końcowa, dalej: pliki logu
check_chain() {
	local initial=$1 final=$2 left right
	shift 2
	left=$({ cat "$@" | cut -f4; echo "$final"; } | sort -n)
	right=$({ cat "$@" | cut -f5; echo "$initial"; } | sort -n)
	if [ "$left" != "$right" ]; then
		problem "łańcuch OLD -> NEW w logu jest niespójny (utracona aktualizacja / brak sekcji krytycznej)"
	fi
}

report() {
	local name=$1
	TOTAL=$((TOTAL + 1))
	if [ -z "$PROBLEMS" ]; then
		echo -e "${GREEN}[PASS] $name${NC}"
	else
		echo -e "${RED}[FAIL] $name${NC}"
		printf '%s' "$PROBLEMS"
		if [ -s actual.err ]; then
			echo "stderr:"
			head -20 actual.err
		fi
		ERRORS=$((ERRORS + 1))
	fi
	echo ""
	cd "$BASE" || exit 1
}

# ---------------------------------------------------------------------------
# Testy
# ---------------------------------------------------------------------------

echo -e "${BLUE}Test 1: przykład z treści zadania${NC}"
new_case
printf '5\n1\n7\n-2\n10\n' > tasks.txt
write_op_sum counter-operation.sh 0.05
launch tasks.txt 3 counter.txt log.txt counter-operation.sh
finish
expect_rc 0
expect_counter counter.txt 21
check_log log.txt tasks.txt counter-operation.sh 3
check_chain 0 21 log.txt
report "Test 1 (5 zadań, 3 workery => 21)"

echo -e "${BLUE}Test 2: automatyczny test z treści zadania (seq 1 1000)${NC}"
new_case
seq 1 1000 > tasks.txt
write_op_sum counter-operation.sh 0.01
launch tasks.txt 8 counter.txt log.txt counter-operation.sh
finish
expect_rc 0
expect_counter counter.txt 500500
check_log log.txt tasks.txt counter-operation.sh 8
check_chain 0 500500 log.txt
report "Test 2 (1000 zadań, 8 workerów => 500500)"

echo -e "${BLUE}Test 3: istniejąca wartość początkowa licznika${NC}"
new_case
seq 1 20 > tasks.txt
printf '100\n' > counter.txt
write_op_sum op.sh 0.01
launch tasks.txt 4 counter.txt log.txt op.sh
finish
expect_rc 0
expect_counter counter.txt 310
check_log log.txt tasks.txt op.sh 4
check_chain 100 310 log.txt
report "Test 3 (start od 100 => 310)"

echo -e "${BLUE}Test 4: operacja inna niż dodawanie (max)${NC}"
new_case
printf '%s\n' 3 -7 42 0 17 -100 41 8 > tasks.txt
write_op_max op.sh
launch tasks.txt 3 counter.txt log.txt op.sh
finish
expect_rc 0
expect_counter counter.txt 42
check_log log.txt tasks.txt op.sh 3
check_chain 0 42 log.txt
report "Test 4 (max => 42)"

echo -e "${BLUE}Test 5: blokada COUNTER_FILE.lock trzymana podczas calculate_counter${NC}"
new_case
seq 1 40 > tasks.txt
cat > op.sh <<'EOF'
calculate_counter() {
    local old="$1"
    local value="$2"

    if ! mkdir in_section.d 2>/dev/null; then
        : > violation_overlap
    fi
    if flock -n counter.txt.lock true; then
        : > violation_nolock
    fi
    sleep 0.02
    rmdir in_section.d 2>/dev/null
    printf '%s\n' "$((old + value))"
}
EOF
write_op_sum pure.sh 0
launch tasks.txt 6 counter.txt log.txt op.sh
finish
expect_rc 0
expect_counter counter.txt 820
[ -e violation_overlap ] && problem "dwa wywołania calculate_counter wykonywały się równocześnie"
[ -e violation_nolock ] && problem "podczas calculate_counter blokada counter.txt.lock nie była trzymana"
check_log log.txt tasks.txt pure.sh 6
check_chain 0 820 log.txt
report "Test 5 (sekcja krytyczna obejmuje calculate_counter)"

echo -e "${BLUE}Test 6: równoległy proces testerki używający tej samej blokady${NC}"
new_case
seq 1 200 > tasks.txt
write_op_sum op.sh 0.01
(
	# shellcheck disable=SC1091
	source ./op.sh
	for ((k = 0; k < 50; k++)); do
		(
			flock 9 || exit 1
			if [ -f counter.txt ]; then old=$(cat counter.txt); else old=0; fi
			new=$(calculate_counter "$old" 1000)
			tmp=$(mktemp counter.txt.tester.XXXXXX)
			printf '%s\n' "$new" > "$tmp"
			mv -- "$tmp" counter.txt
			printf '%s\t%s\t%s\t%s\t%s\n' "$BASHPID" 0 1000 "$old" "$new" >> tester.log
		) 9> counter.txt.lock
		sleep 0.01
	done
) &
TESTER=$!
launch tasks.txt 4 counter.txt log.txt op.sh
finish
wait "$TESTER"
expect_rc 0
expect_counter counter.txt 70100
check_log log.txt tasks.txt op.sh 4
check_chain 0 70100 log.txt tester.log
report "Test 6 (program + testerka => 20100 + 50*1000 = 70100)"

echo -e "${BLUE}Test 7: więcej workerów niż zadań${NC}"
new_case
printf '3\n4\n' > tasks.txt
write_op_sum op.sh 0.05
launch tasks.txt 5 counter.txt log.txt op.sh
finish
expect_rc 0
expect_counter counter.txt 7
check_log log.txt tasks.txt op.sh 5
report "Test 7 (2 zadania, 5 workerów => 7)"

echo -e "${BLUE}Test 8: pusty plik TASKS${NC}"
new_case
: > tasks.txt
printf '7\n' > counter.txt
write_op_sum op.sh 0.01
launch tasks.txt 3 counter.txt log.txt op.sh
finish
expect_rc 0
expect_counter counter.txt 7
if [ -s log.txt ]; then
	problem "log nie jest pusty"
fi
report "Test 8 (brak zadań => licznik bez zmian)"

echo -e "${BLUE}Test 9: puste linie i brak znaku nowej linii na końcu${NC}"
new_case
printf '3\n\n\n4\n\n-1\n\n5' > tasks.txt
write_op_sum op.sh 0.01
launch tasks.txt 2 counter.txt log.txt op.sh
finish
expect_rc 0
expect_counter counter.txt 11
check_log log.txt tasks.txt op.sh 2
check_chain 0 11 log.txt
report "Test 9 (puste linie pomijane, ID 1..4, ostatnia linia bez znaku nowej linii => 11)"

echo -e "${BLUE}Test 10: ścieżki ze spacjami i względny OPERATION_FILE${NC}"
new_case
mkdir "dane x" decoy
seq 1 10 > "dane x/zadania.txt"
write_op_sum op.sh 0.01
# Pułapka: 'source op.sh' bez ukośnika szuka najpierw w $PATH.
cat > decoy/op.sh <<'EOF'
calculate_counter() {
    printf '%s\n' 999999
}
EOF
PATH="$CASE_DIR/decoy:$PATH" launch "dane x/zadania.txt" 3 "dane x/licznik.txt" "dane x/log x.txt" op.sh
finish
expect_rc 0
expect_counter "dane x/licznik.txt" 55
check_log "dane x/log x.txt" "dane x/zadania.txt" op.sh 3
check_chain 0 55 "dane x/log x.txt"
[ -e "dane x/licznik.txt.lock" ] || problem "blokada nie była zakładana na 'dane x/licznik.txt.lock'"
report "Test 10 (spacje w ścieżkach, source op.sh z bieżącego katalogu)"

echo -e "${BLUE}Test 11: błąd w calculate_counter${NC}"
new_case
seq 1 30 > tasks.txt
cat > op.sh <<'EOF'
calculate_counter() {
    local old="$1"
    local value="$2"

    sleep 0.01
    if (( value == 13 )); then
        printf 'calculate_counter: pechowa trzynastka\n' >&2
        return 1
    fi
    printf '%s\n' "$((old + value))"
}
EOF
launch tasks.txt 3 counter.txt log.txt op.sh
finish
if [ "$RC" -eq 0 ]; then
	problem "kod wyjścia 0 mimo błędu calculate_counter"
fi
expect_counter_well_formed counter.txt
if [ -f log.txt ] && cut -f2 log.txt | grep -qx 13; then
	problem "w logu jest wpis dla zadania zakończonego błędem"
fi
report "Test 11 (calculate_counter zwraca 1 => kod != 0, bez zawieszenia)"

echo -e "${BLUE}Test 12: SIGTERM w trakcie pracy${NC}"
new_case
seq 1 200 > tasks.txt
write_op_sum op.sh 0.05
launch tasks.txt 4 counter.txt log.txt op.sh
sleep 1
kill -TERM "$PID" 2>/dev/null
finish
expect_rc 143
expect_counter_well_formed counter.txt
report "Test 12 (SIGTERM => kod 143, sprzątanie)"

echo -e "${BLUE}Test 13: SIGINT w trakcie pracy${NC}"
new_case
seq 1 200 > tasks.txt
write_op_sum op.sh 0.05
# Bez kontroli zadań procesy w tle ignorują SIGINT, więc uruchamiamy pod set -m
# (proces dostaje wtedy własną grupę: PID == PGID).
set -m
"$PROG" tasks.txt 4 counter.txt log.txt op.sh > actual.out 2> actual.err &
PID=$!
set +m
sleep 1
kill -INT "$PID" 2>/dev/null
finish
expect_rc 130
expect_counter_well_formed counter.txt
report "Test 13 (SIGINT => kod 130, sprzątanie)"

echo -e "${BLUE}Testy 14-20: błędne wywołania${NC}"
error_case() {
	local name=$1
	shift
	new_case
	printf '1\n2\n' > tasks.txt
	write_op_sum op.sh 0
	printf 'inna_funkcja() { :; }\n' > nocalc.sh
	launch "$@"
	finish
	expect_rc 1
	[ -e counter.txt ] && problem "utworzono plik licznika mimo błędnego wywołania"
	report "$name"
}
error_case "Test 14 (brak argumentów)"
error_case "Test 15 (4 argumenty)" tasks.txt 2 counter.txt log.txt
error_case "Test 16 (brak pliku TASKS)" nie_ma.txt 2 counter.txt log.txt op.sh
error_case "Test 17 (WORKERS = 0)" tasks.txt 0 counter.txt log.txt op.sh
error_case "Test 18 (WORKERS = abc)" tasks.txt abc counter.txt log.txt op.sh
error_case "Test 19 (WORKERS = -2)" tasks.txt -2 counter.txt log.txt op.sh
error_case "Test 20 (OPERATION_FILE bez calculate_counter)" tasks.txt 2 counter.txt log.txt nocalc.sh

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
