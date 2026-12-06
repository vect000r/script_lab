#!/bin/bash
set -u

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'
ERRORS=0
TOTAL=0

echo -e "${BLUE}=== URUCHAMIANIE TESTÓW DLA server.sh, client.sh, control.sh ===${NC}\n"

for f in server.sh client.sh control.sh; do
	if [ ! -x "./$f" ]; then
		echo -e "${RED}[BŁĄD] ./$f nie istnieje lub nie ma praw wykonywalności!${NC}"
		exit 1
	fi
done

for tool in socat nc; do
	if ! command -v "$tool" >/dev/null 2>&1; then
		echo -e "${RED}[BŁĄD] brak programu $tool (np. pacman -S socat openbsd-netcat)${NC}"
		exit 1
	fi
done

BASE=$(mktemp -d)
TEST_DIR="$BASE/katalog ze spacja"
FAKE_HOME="$BASE/home"
mkdir -p -- "$TEST_DIR" "$FAKE_HOME/.config"
cp server.sh client.sh control.sh "$TEST_DIR/"
export HOME="$FAKE_HOME"

DEFAULT_PORT=6789
CONF_PORT=16543
ARG_PORT=16544
BUSY_PORT=16545
BLOCKER_PID=

CTL="$TEST_DIR/control.sh"
SRV="$TEST_DIR/server.sh"
CLI="$TEST_DIR/client.sh"

cleanup() {
	"$CTL" stop >/dev/null 2>&1
	[ -n "$BLOCKER_PID" ] && kill "$BLOCKER_PID" 2>/dev/null
	rm -rf -- "$BASE"
}

trap cleanup EXIT

send_query() {
	printf '%s\n' "$1" | nc localhost "$2"
}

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

cd "$BASE" || exit 1

if send_query '?' "$DEFAULT_PORT" >/dev/null 2>&1; then
	echo -e "${RED}[BŁĄD] port $DEFAULT_PORT jest już zajęty, zatrzymaj działający serwer przed testami${NC}"
	exit 1
fi

echo -e "${BLUE}Test 1: start bez argumentów nic nie wypisuje na stdout${NC}"
OUT=$("$CTL" start)
check "Test 1 (start, pusty stdout)" "" "$OUT"

echo -e "${BLUE}Test 2: status wypisuje sam PID działającego procesu${NC}"
PID=$("$CTL" status)
if [[ $PID =~ ^[0-9]+$ ]] && kill -0 "$PID" 2>/dev/null; then
	RES=ok
else
	RES="niepoprawny PID: '$PID'"
fi
check "Test 2 (status = PID żywego procesu)" "ok" "$RES"

echo -e "${BLUE}Test 3: server.pid w katalogu control.sh${NC}"
check "Test 3 (zawartość server.pid)" "$PID" "$(cat "$TEST_DIR/server.pid" 2>/dev/null)"

echo -e "${BLUE}Test 4: ponowny start nie tworzy drugiej instancji${NC}"
OUT=$("$CTL" start; "$CTL" start "$ARG_PORT")
check "Test 4a (ponowny start, pusty stdout)" "" "$OUT"
check "Test 4b (PID bez zmian)" "$PID" "$("$CTL" status)"

echo -e "${BLUE}Test 5: client.sh test1 przy liczniku 0${NC}"
check "Test 5 (client.sh test1)" $'0\n2\n3' "$("$CLI" test1)"

echo -e "${BLUE}Test 6: zapytania w stylu testerki (echo | nc)${NC}"
OUT=$(send_query '?' "$DEFAULT_PORT"; send_query INC "$DEFAULT_PORT"; send_query '?' "$DEFAULT_PORT")
check "Test 6 (? INC ?)" $'3\n4' "$OUT"

echo -e "${BLUE}Test 7: INC nie zwraca żadnych bajtów${NC}"
check "Test 7 (odpowiedź na INC)" "0" "$(send_query INC "$DEFAULT_PORT" | wc -c)"

echo -e "${BLUE}Test 8: counter.txt w katalogu server.sh${NC}"
check "Test 8 (counter.txt)" "5" "$(cat "$TEST_DIR/counter.txt" 2>/dev/null)"
if [ -e "$BASE/counter.txt" ]; then
	echo -e "${RED}[FAIL] counter.txt powstał w katalogu bieżącym zamiast katalogu skryptu${NC}"
	ERRORS=$((ERRORS + 1))
fi

echo -e "${BLUE}Test 9: stop${NC}"
OUT=$("$CTL" stop)
check "Test 9a (stop, pusty stdout)" "" "$OUT"
check "Test 9b (status po stop pusty)" "" "$("$CTL" status)"
if kill -0 "$PID" 2>/dev/null || [ -e "$TEST_DIR/server.pid" ] || send_query '?' "$DEFAULT_PORT" >/dev/null 2>&1; then
	RES="serwer nadal działa lub server.pid istnieje"
else
	RES=ok
fi
check "Test 9c (proces zakończony, port wolny, brak server.pid)" "ok" "$RES"

echo -e "${BLUE}Test 10: licznik odczytany z counter.txt po ponownym starcie${NC}"
"$CTL" start
check "Test 10 (? po restarcie)" "5" "$(send_query '?' "$DEFAULT_PORT")"
"$CTL" stop

echo -e "${BLUE}Test 11: nieaktualny server.pid${NC}"
sleep 0 &
DEAD_PID=$!
wait "$DEAD_PID"
printf '%s\n' "$DEAD_PID" > "$TEST_DIR/server.pid"
check "Test 11a (status przy martwym PID)" "" "$("$CTL" status)"
printf '%s\n' "$DEAD_PID" > "$TEST_DIR/server.pid"
OUT=$("$CTL" start)
NEW_PID=$("$CTL" status)
if [ -z "$OUT" ] && [[ $NEW_PID =~ ^[0-9]+$ ]] && [ "$NEW_PID" != "$DEAD_PID" ]; then
	RES=ok
else
	RES="stdout='$OUT' pid='$NEW_PID'"
fi
check "Test 11b (start mimo nieaktualnego server.pid)" "ok" "$RES"
"$CTL" stop

echo -e "${BLUE}Test 12: port z ~/.config/server.conf${NC}"
printf '%s\n' "$CONF_PORT" > "$HOME/.config/server.conf"
"$CTL" start
check "Test 12a (serwer na porcie z server.conf)" "5" "$(send_query '?' "$CONF_PORT")"
check "Test 12b (client.sh używa portu z server.conf)" $'5\n7\n8' "$("$CLI" test1)"

echo -e "${BLUE}Test 13: restart z portem z argumentu (priorytet nad server.conf)${NC}"
OUT=$("$CTL" restart "$ARG_PORT")
check "Test 13a (restart, pusty stdout)" "" "$OUT"
check "Test 13b (serwer na porcie z argumentu)" "8" "$(send_query '?' "$ARG_PORT")"
if send_query '?' "$CONF_PORT" >/dev/null 2>&1; then
	RES="stary port nadal nasłuchuje"
else
	RES=ok
fi
check "Test 13c (stary port zwolniony)" "ok" "$RES"
"$CTL" stop
rm -f -- "$HOME/.config/server.conf"

echo -e "${BLUE}Test 14: server.sh na zajętym porcie${NC}"
socat "TCP-LISTEN:$BUSY_PORT,reuseaddr,fork" EXEC:cat 2>/dev/null &
BLOCKER_PID=$!
sleep 0.3
"$SRV" -p "$BUSY_PORT" > "$BASE/out" 2> "$BASE/err"
RC=$?
check "Test 14a (stderr)" "Port $BUSY_PORT is unavailable" "$(cat "$BASE/err")"
check "Test 14b (pusty stdout)" "0" "$(wc -c < "$BASE/out")"
if [ "$RC" -ne 0 ]; then RES=ok; else RES="kod 0"; fi
check "Test 14c (niezerowy kod wyjścia)" "ok" "$RES"

echo -e "${BLUE}Test 15: control.sh start na zajętym porcie${NC}"
OUT=$("$CTL" start "$BUSY_PORT" 2>/dev/null)
RC=$?
if [ "$RC" -ne 0 ] && [ -z "$OUT" ] && [ ! -e "$TEST_DIR/server.pid" ] && [ -z "$("$CTL" status)" ]; then
	RES=ok
else
	RES="kod=$RC stdout='$OUT'"
fi
check "Test 15 (błąd startu, brak server.pid)" "ok" "$RES"
kill "$BLOCKER_PID" 2>/dev/null
wait "$BLOCKER_PID" 2>/dev/null
BLOCKER_PID=

echo -e "${BLUE}Test 16: server.sh -p uruchomiony bezpośrednio i zatrzymany sygnałem${NC}"
"$SRV" -p "$ARG_PORT" </dev/null >/dev/null &
SRV_PID=$!
sleep 0.5
check "Test 16a (bezpośredni server.sh)" "8" "$(send_query '?' "$ARG_PORT")"
kill "$SRV_PID"
wait "$SRV_PID" 2>/dev/null
sleep 0.2
if send_query '?' "$ARG_PORT" >/dev/null 2>&1; then
	RES="socat nasłuchuje po zabiciu server.sh"
else
	RES=ok
fi
check "Test 16b (kill server.sh zamyka nasłuch)" "ok" "$RES"

echo -e "${BLUE}Test 17: stop gdy serwer nie działa${NC}"
OUT=$("$CTL" stop)
RC=$?
check "Test 17 (stop bez serwera)" "0:" "$RC:$OUT"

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
