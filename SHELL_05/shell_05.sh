#!/bin/bash
set -u

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'
ERRORS=0
TOTAL=0

echo -e "${BLUE}=== URUCHAMIANIE TESTÓW DLA report ===${NC}\n"

if [ ! -x "./report" ]; then
	echo -e "${RED}[BŁĄD] ./report nie istnieje lub nie ma praw wykonywalności!${NC}"
	exit 1
fi

TEST_DIR="report_test_env"
rm -rf -- "$TEST_DIR"
mkdir -p -- "$TEST_DIR"

cleanup() {
	rm -rf -- "$TEST_DIR"
}

trap cleanup EXIT

printf 'A\t1001\t80\nA\t1002\t40\nA\t1003\t50\nB\t2001\t90\nB\t2002\t10\nD\t4001\t100\n' > "$TEST_DIR/wyniki.tsv"

cat > "$TEST_DIR/config.json" << 'EOF'
{
  "passing_score": 50,
  "groups": ["A", "B", "C"]
}
EOF

printf '{"groups":["B","A","C"],"passing_score":60}' > "$TEST_DIR/oneline.json"
printf '{"passing_score": 50, "groups": []}' > "$TEST_DIR/empty_groups.json"
printf '{"groups": ["A"]}' > "$TEST_DIR/no_score.json"
printf '{"passing_score": 50, "groups": [' > "$TEST_DIR/broken.json"
: > "$TEST_DIR/empty.tsv"
printf 'Grupa 1\ts 1\t100\nGrupa 1\ts 2\t0\nGrupa 1\ts 3\t1\nX\tx\t7\n' > "$TEST_DIR/spaces.tsv"
printf '{\n\t"groups" : [ "Grupa 1" , "X" ],\n\t"passing_score" : 1\n}\n' > "$TEST_DIR/spaces.json"

check() {
	local name=$1 expected=$2 actual=$3
	TOTAL=$((TOTAL + 1))
	if [ "$actual" = "$expected" ]; then
		echo -e "${GREEN}[PASS] $name${NC}"
	else
		echo -e "${RED}[FAIL] $name: Niepoprawny wynik:${NC}"
		echo "Otrzymano:"
		printf '%s\n' "$actual" | cat -A
		echo "Oczekiwano:"
		printf '%s\n' "$expected" | cat -A
		ERRORS=$((ERRORS + 1))
	fi
	echo ""
}

echo -e "${BLUE}Test 1: przykład z treści zadania${NC}"
OUT=$(./report "$TEST_DIR/wyniki.tsv" "$TEST_DIR/config.json"; printf x)
EXPECTED=$(cat << 'EOF'
Group A:
Students: 3
Passed: 2
Failed: 1
Average: 56.67

Group B:
Students: 2
Passed: 1
Failed: 1
Average: 50.00

Group C:
Students: 0
Passed: 0
Failed: 0
Average: 0.00
EOF
)
check "Test 1 (przykład, zakończony znakiem nowej linii bez pustej linii)" "$EXPECTED"$'\n'x "$OUT"

echo -e "${BLUE}Test 2: JSON w jednej linii, inna kolejność pól i grup, próg 60${NC}"
OUT=$(./report "$TEST_DIR/wyniki.tsv" "$TEST_DIR/oneline.json")
EXPECTED=$(cat << 'EOF'
Group B:
Students: 2
Passed: 1
Failed: 1
Average: 50.00

Group A:
Students: 3
Passed: 1
Failed: 2
Average: 56.67

Group C:
Students: 0
Passed: 0
Failed: 0
Average: 0.00
EOF
)
check "Test 2 (JSON w jednej linii)" "$EXPECTED" "$OUT"

echo -e "${BLUE}Test 3: spacje w nazwach grup i ID, nietypowe formatowanie JSON${NC}"
OUT=$(./report "$TEST_DIR/spaces.tsv" "$TEST_DIR/spaces.json")
EXPECTED=$(cat << 'EOF'
Group Grupa 1:
Students: 3
Passed: 2
Failed: 1
Average: 33.67

Group X:
Students: 1
Passed: 1
Failed: 0
Average: 7.00
EOF
)
check "Test 3 (spacje w nazwach)" "$EXPECTED" "$OUT"

echo -e "${BLUE}Test 4: pusty plik TSV${NC}"
OUT=$(./report "$TEST_DIR/empty.tsv" "$TEST_DIR/config.json")
EXPECTED=$(cat << 'EOF'
Group A:
Students: 0
Passed: 0
Failed: 0
Average: 0.00

Group B:
Students: 0
Passed: 0
Failed: 0
Average: 0.00

Group C:
Students: 0
Passed: 0
Failed: 0
Average: 0.00
EOF
)
check "Test 4 (pusty TSV)" "$EXPECTED" "$OUT"

echo -e "${BLUE}Test 5: pusta lista grup${NC}"
OUT=$(./report "$TEST_DIR/wyniki.tsv" "$TEST_DIR/empty_groups.json")
check "Test 5 (pusta lista grup)" "" "$OUT"

echo -e "${BLUE}Test 6: brak tabulatorów w raporcie${NC}"
TABS=$(./report "$TEST_DIR/wyniki.tsv" "$TEST_DIR/config.json" | grep -c $'\t')
check "Test 6 (brak tabulatorów)" "0" "$TABS"

run_error_test() {
	local name=$1
	shift
	local out status
	out=$(./report "$@" 2>/dev/null)
	status=$?
	TOTAL=$((TOTAL + 1))
	if [ "$status" -ne 0 ] && [ -z "$out" ] && [ -n "$(./report "$@" 2>&1 >/dev/null)" ]; then
		echo -e "${GREEN}[PASS] $name (kod $status, komunikat na stderr, pusty stdout)${NC}"
	else
		echo -e "${RED}[FAIL] $name: kod=$status, stdout='$out'${NC}"
		ERRORS=$((ERRORS + 1))
	fi
	echo ""
}

echo -e "${BLUE}Testy 7-11: obsługa błędów${NC}"
run_error_test "Test 7 (brak argumentów)"
run_error_test "Test 8 (za dużo argumentów)" "$TEST_DIR/wyniki.tsv" "$TEST_DIR/config.json" extra
run_error_test "Test 9 (nieistniejący plik TSV)" "$TEST_DIR/brak.tsv" "$TEST_DIR/config.json"
run_error_test "Test 10 (uszkodzony JSON)" "$TEST_DIR/wyniki.tsv" "$TEST_DIR/broken.json"
run_error_test "Test 11 (brak passing_score)" "$TEST_DIR/wyniki.tsv" "$TEST_DIR/no_score.json"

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
