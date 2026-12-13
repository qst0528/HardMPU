; MPUTEST.COM - MPU-401 MIDI IN / recording behaviour test for PC-98
; (MPU-PC98 at E0D0h/E0D2h, or HardMPU)
;
; Runs a list of tests. Each test resets the MPU, sends commands, and
; prints every byte the MPU sends to the host, in order, so a real
; MPU-PC98 and HardMPU can be compared.
;
; For tests that need MIDI IN, connect the MPU's MIDI OUT and MIDI IN to
; a PC running mpuloop.py (two cables, crossed). At the start of each
; test MPUTEST sends a marker F0 7D 01 nn F7 to MIDI OUT with $DF;
; mpuloop.py answers with the MIDI IN data for test nn and logs all that
; comes out of MIDI OUT (MIDI THRU, MIDI START/STOP, clocks).
;
;   MPUTEST > RESULT.TXT       MPU at E0D0h
;   MPUTEST P=C4 > RESULT.TXT  MPU at C4D0h
;   MPUTEST S                  look for an MPU at C0D0h-FCD0h (reads only)
;   MPUTEST F > RESULT.TXT     FULL TEST: also T31-T48 (switches and
;                              cases the first run left out)
;   MPUTEST X > RESULT.TXT     only T48: 200 EXCLUSIVEs to MIDI OUT, to see
;                              whether an F8 inside one loses it
;   MPUTEST I > INT.TXT        interrupt test: hooks IR3, IR5, IR6 and IR12
;                              (J1: INT0, INT1, INT2, INT5), counts the
;                              interrupts for 10 ACKs, then 20 s of UART
;                              mode with a MIDI keyboard on MIDI IN (each
;                              byte is echoed to MIDI OUT). An MPU whose
;                              INT is not driven (HardMPU(98) v1.01 with
;                              74LS241 as U4) gives no interrupts.
;   MPUTEST R1                 reset test, step 1: put the MPU in UART mode
;                              and leave it so. Then press the PC's reset
;                              button, boot again and run MPUTEST R2.
;   MPUTEST R2 > RESET.TXT     reset test, step 2: sends nothing first; plays
;                              a note through the data port (sounds only in
;                              UART mode) and listens 10 s to MIDI IN. Data
;                              means the MPU was not reset by RESET0.
;                              R2 must come last: MPUTEST P=C4 R2
;   MPUTEST L                  read the status port (xxD2h) over and over,
;                              writing nothing, until a key: #COMR pulses
;                              all the time, for a tester or logic probe.
;                              Shows the value read when it changes.
;   MPUTEST M                  play 64 wood block clicks on channel 10 at
;                              tempo 120 through track 1 (intelligent mode
;                              playback), for checking the tempo by ear or
;                              with a recording: first to last click 31.5 s
;
; Delays use port 5Fh (about 0.6 us per write) and are only approximate;
; the timing bytes the MPU sends tell the real clock counts.
;
; Build: nasm -f bin -o MPUTEST.COM mputest.asm

	cpu	8086
	org	100h

; ports: data at xxD0h, status / command at xxD2h; xx is E0h unless P=xx
DSR	equ	80h		; 0 = data to read
DRR	equ	40h		; 0 = ready for a byte
BUFMAX	equ	8000

; test script opcodes
OP_END	equ	0
OP_CMD	equ	1		; CMD x      send command
OP_DAT	equ	2		; DAT x      send data byte
OP_WAIT	equ	3		; WAIT ms    wait, reading data
OP_MARK	equ	4		; MARK n     $DF F0 7D 01 n F7 (tells mpuloop.py the test)
OP_SHOW	equ	5		; SHOW str   print label and bytes read, clear
OP_TEST	equ	6		; TEST str   reset the MPU, clear, print title
OP_FULL	equ	7		; FULL       stop here unless F (FULL TEST) was given
OP_SLEEP equ	8		; SLEEP ms   wait without reading (the MPU's buffer fills)
OP_XFLOOD equ	9		; XFLOOD     200 x $DF F0 7D 02 nn mm F7, 2 ms apart

%macro CMD 1
	db	OP_CMD,%1
%endmacro
%macro DAT 1
	db	OP_DAT,%1
%endmacro
%macro WAIT 1
	db	OP_WAIT
	dw	%1
%endmacro
%macro MARK 1
	db	OP_MARK,%1
%endmacro
%macro SHOW 1
	db	OP_SHOW
	dw	%1
%endmacro
%macro TEST 1
	db	OP_TEST
	dw	%1
%endmacro
%macro FULL 0
	db	OP_FULL
%endmacro
%macro SLEEP 1
	db	OP_SLEEP
	dw	%1
%endmacro
%macro XFLOOD 0
	db	OP_XFLOOD
%endmacro

start:
	; command line: S = scan, P=xx = port xxD0h, F = FULL TEST
	mov	si,81h
.arg:	lodsb
	cmp	al,0Dh
	je	.argend
	and	al,0DFh
	cmp	al,'S'
	je	scan
	cmp	al,'F'
	jne	.notf
	mov	byte [full],1
	jmp	.arg
.notf:	cmp	al,'X'
	jne	.notx
	mov	byte [xonly],1
	jmp	.arg
.notx:	cmp	al,'M'
	jne	.notm
	mov	byte [mflag],1
	jmp	.arg
.notm:	cmp	al,'I'
	jne	.noti
	mov	byte [iflag],1
	jmp	.arg
.noti:	cmp	al,'L'
	jne	.notl
	jmp	lread			; L: before any command to the MPU
.notl:	cmp	al,'R'
	jne	.notr
	lodsb
	cmp	al,'2'
	jne	.r1
	jmp	rtest2			; R2: before any command to the MPU
.r1:	mov	byte [rflag],1
	jmp	.arg
.notr:	cmp	al,'P'
	jne	.arg
	lodsb
	cmp	al,'='
	jne	.arg
	call	gethex
	mov	ah,al
	call	gethex
	mov	cl,4
	shl	ah,cl
	or	ah,al
	mov	[datap+1],ah
	mov	[statp+1],ah
.argend:
	mov	dx,msg_title
	call	puts
	mov	al,[datap+1]
	call	puthex
	mov	dx,msg_d0h
	call	puts
	cmp	byte [full],0
	je	.nofull
	mov	dx,msg_full
	call	puts
.nofull:
	; reset twice in case it is in UART mode
	mov	al,0FFh
	call	cmd
	mov	cx,50
	call	waitms
	call	clearbuf
	mov	al,0FFh
	call	cmd
	mov	cx,100
	call	waitms
	cmp	word [bufn],0
	jne	.ok
	mov	dx,msg_nompu
	call	puts
	jmp	exit
.ok:	call	clearbuf
	cmp	byte [iflag],0
	je	.noint
	jmp	itest
.noint:	cmp	byte [rflag],0
	je	.norst
	jmp	rtest1
.norst:	cmp	byte [mflag],0
	je	.nomusic
	jmp	music
.nomusic:
	mov	si,script
	cmp	byte [xonly],0
	je	run
	mov	si,script_x
run:	lodsb
	cmp	al,OP_END
	je	.end
	cmp	al,OP_CMD
	jne	.n1
	lodsb
	call	cmd
	jmp	run
.n1:	cmp	al,OP_DAT
	jne	.n2
	lodsb
	call	dat
	jmp	run
.n2:	cmp	al,OP_WAIT
	jne	.n3
	lodsw
	mov	cx,ax
	call	waitms
	jmp	run
.n3:	cmp	al,OP_MARK
	jne	.n4
	lodsb
	mov	ah,al
	mov	al,0DFh
	call	cmd
	mov	al,0F0h
	call	dat
	mov	al,7Dh
	call	dat
	mov	al,01h
	call	dat
	mov	al,ah
	call	dat
	mov	al,0F7h
	call	dat
	mov	cx,20
	call	waitms
	call	clearbuf		; drop the ACK of $DF
	jmp	run
.n4:	cmp	al,OP_SHOW
	jne	.n5
	lodsw
	mov	dx,ax
	push	si
	call	show
	pop	si
	jmp	run
.n5:	cmp	al,OP_TEST
	jne	.n6
	lodsw
	push	ax
	mov	al,0FFh
	call	cmd
	mov	cx,100
	call	waitms
	call	clearbuf
	pop	dx
	call	puts
	mov	dx,msg_crlf
	call	puts
	jmp	run
.n6:	cmp	al,OP_FULL
	jne	.n7
	cmp	byte [full],0
	je	.end
	jmp	run
.n7:	cmp	al,OP_SLEEP
	jne	.n8
	lodsw
	mov	cx,ax
	call	sleepms
	jmp	run
.n8:	cmp	al,OP_XFLOOD
	jne	.end			; unknown opcode: stop
	call	xflood
	jmp	run
.end:
	mov	al,0FFh
	call	cmd
	mov	cx,100
	call	waitms
exit:
	mov	ax,4C00h
	int	21h

; ---- test script ----
; MIDI IN data for each MARK is in mpuloop.py; it starts 200 ms after the mark.

script:
	TEST	t1
	MARK	1
	CMD	22h
	WAIT	50
	SHOW	l_22
	WAIT	200
	SHOW	l_wait
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t2
	MARK	2
	CMD	22h
	WAIT	250
	SHOW	l_22
	CMD	0ABh
	WAIT	50
	SHOW	l_ab
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t3
	MARK	3
	CMD	22h
	WAIT	3000
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t4
	MARK	4
	CMD	20h
	WAIT	200
	SHOW	l_20
	CMD	02h
	WAIT	200
	SHOW	l_02
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t5
	MARK	5
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t10			; notes, running status, FE and F8 from MIDI IN
	MARK	10
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t11			; bender, control, after touch: default ($86)
	MARK	11
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t12			; same with $87
	CMD	87h
	MARK	12
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t13			; acceptable channels: ch 1 only
	CMD	0EEh
	DAT	01h
	CMD	0EFh
	DAT	00h
	MARK	13
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t14			; $88 thru off, ch 1 only acceptable
	CMD	0EEh
	DAT	01h
	CMD	0EFh
	DAT	00h
	CMD	88h
	MARK	14
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t15			; $33 $88 all thru off
	CMD	0EEh
	DAT	01h
	CMD	0EFh
	DAT	00h
	CMD	33h
	CMD	88h
	MARK	15
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t16			; ALL NOTES OFF from MIDI IN
	MARK	16
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t17			; MODE messages, default
	MARK	17
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t18			; MODE messages with $35
	CMD	35h
	MARK	18
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t19			; EXCLUSIVE, default
	MARK	19
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t20			; EXCLUSIVE with $97, ended by F7 and by a status
	CMD	97h
	MARK	20
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t21			; EXCLUSIVE THRU $37
	CMD	37h
	MARK	21
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t22			; DATA IN STOP $8B
	CMD	8Bh
	MARK	22
	WAIT	1500
	SHOW	l_data

	TEST	t23			; DATA IN STOP $8B with $34
	CMD	34h
	CMD	8Bh
	MARK	23
	WAIT	1500
	SHOW	l_data

	TEST	t24			; $20 stand-by, FA / FC from MIDI IN
	MARK	24
	CMD	20h
	WAIT	1500
	SHOW	l_20w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t25			; same with $39 REAL TIME TO HOST
	CMD	39h
	MARK	25
	CMD	20h
	WAIT	1500
	SHOW	l_20w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t26			; PROGRAM CHANGE TABLE: changes before $22
	MARK	26
	WAIT	800
	SHOW	l_wait
	CMD	22h
	WAIT	300
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t27			; same, ch 1 only acceptable
	CMD	0EEh
	DAT	01h
	CMD	0EFh
	DAT	00h
	MARK	27
	WAIT	800
	SHOW	l_wait
	CMD	22h
	WAIT	300
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t28			; COMMON with $38, while recording
	CMD	38h
	MARK	28
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t29			; CLOCK TO HOST $95 while stopped
	CMD	95h
	MARK	29
	WAIT	1000
	SHOW	l_wait

	TEST	t30			; UART mode
	CMD	3Fh
	WAIT	50
	SHOW	l_3f
	MARK	30
	WAIT	1500
	SHOW	l_data

	; ---- FULL TEST: switches and cases T1-T30 leave out ----
	FULL

	TEST	t31			; $30 ALL NOTES OFF : OFF (same input as T16)
	CMD	30h
	MARK	31
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t32			; $32 NO REAL TIME: no F8/FA/FC on MIDI OUT
	CMD	32h
	MARK	32
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t33			; $88 then $89, $8B then $8A: back to defaults
	CMD	88h
	CMD	89h
	CMD	8Bh
	CMD	8Ah
	MARK	33
	WAIT	1500
	SHOW	l_data

	TEST	t34			; $8C SEND MEASURE END : OFF
	CMD	8Ch
	MARK	34
	CMD	22h
	WAIT	3000
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t35			; $90 REAL TIME AFFECTION : OFF (same input as T24)
	CMD	90h
	MARK	35
	CMD	20h
	WAIT	1500
	SHOW	l_20w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t36			; $95 then $94: CLOCK TO HOST off again
	CMD	95h
	CMD	94h
	MARK	36
	WAIT	1000
	SHOW	l_wait

	TEST	t37			; $97 then $96: EXCLUSIVE TO HOST off again
	CMD	97h
	CMD	96h
	MARK	37
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t38			; $B9 clears the PROGRAM CHANGE TABLE
	MARK	38
	WAIT	800
	SHOW	l_wait
	CMD	0B9h
	WAIT	50
	SHOW	l_b9
	CMD	22h
	WAIT	300
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t39			; $BA clears the RECORD COUNTER
	MARK	39
	CMD	22h
	WAIT	150
	SHOW	l_22
	CMD	0BAh
	WAIT	20
	SHOW	l_ba
	CMD	0ABh
	WAIT	50
	SHOW	l_ab
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t40			; $E4 6, $E6 4: measure of 24 MIDI clocks
	CMD	0E4h
	DAT	6
	CMD	0E6h
	DAT	4
	MARK	40
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t41			; $E7 30h with $95: CLOCK TO HOST rate
	CMD	0E7h
	DAT	30h
	CMD	95h
	MARK	41
	WAIT	1000
	SHOW	l_wait

	TEST	t42			; $20 stand-by, then $03 MIDI CONTINUE
	MARK	42
	CMD	20h
	WAIT	200
	SHOW	l_20
	CMD	03h
	WAIT	500
	SHOW	l_03
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t43			; tempo 50 ($E0 32h) while recording
	CMD	0E0h
	DAT	32h
	MARK	43
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t44			; timebase 192 ($C8) while recording
	CMD	0C8h
	MARK	44
	CMD	22h
	WAIT	1500
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t45			; record while playing ($2A), no tracks active
	MARK	45
	CMD	2Ah
	WAIT	1500
	SHOW	l_2a
	CMD	15h
	WAIT	100
	SHOW	l_15

	TEST	t46			; host does not read while MIDI IN comes (buffer full)
	MARK	46
	CMD	22h
	SLEEP	1500
	WAIT	500
	SHOW	l_22s
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t47			; 40 notes held, then ALL NOTES OFF
	MARK	47
	CMD	22h
	WAIT	2000
	SHOW	l_22w
	CMD	11h
	WAIT	100
	SHOW	l_11

	TEST	t48			; 200 EXCLUSIVEs to MIDI OUT while F8 runs
	MARK	48
	XFLOOD
	WAIT	500
	SHOW	l_data
	MARK	49			; tells mpuloop.py that test 48 is over

	db	OP_END

script_x:

	TEST	t48			; 200 EXCLUSIVEs to MIDI OUT while F8 runs
	MARK	48
	XFLOOD
	WAIT	500
	SHOW	l_data
	MARK	49			; tells mpuloop.py that test 48 is over
	db	OP_END

t1	db	'T1 22h start record, 11h stop record$'
t2	db	'T2 ABh request record counter$'
t3	db	'T3 record 3 s, nothing on MIDI IN$'
t4	db	'T4 20h stand-by, then 02h MIDI START$'
t5	db	'T5 11h while not recording$'
t10	db	'T10 notes, running status, FE and F8 on MIDI IN$'
t11	db	'T11 bender, controls, after touch (default 86h)$'
t12	db	'T12 same with 87h bender on$'
t13	db	'T13 acceptable channels: ch 1 only$'
t14	db	'T14 88h thru off, ch 1 only$'
t15	db	'T15 33h 88h all thru off$'
t16	db	'T16 ALL NOTES OFF from MIDI IN$'
t17	db	'T17 MODE messages (default)$'
t18	db	'T18 MODE messages with 35h$'
t19	db	'T19 EXCLUSIVE (default)$'
t20	db	'T20 EXCLUSIVE with 97h$'
t21	db	'T21 EXCLUSIVE THRU 37h$'
t22	db	'T22 DATA IN STOP 8Bh$'
t23	db	'T23 DATA IN STOP 8Bh with 34h$'
t24	db	'T24 20h stand-by, FA/FC from MIDI IN$'
t25	db	'T25 same with 39h$'
t26	db	'T26 PROGRAM CHANGE before 22h$'
t27	db	'T27 same, ch 1 only$'
t28	db	'T28 COMMON with 38h$'
t29	db	'T29 95h clock to host while stopped$'
t30	db	'T30 UART mode$'
t31	db	'T31 30h ALL NOTES OFF off$'
t32	db	'T32 32h NO REAL TIME$'
t33	db	'T33 88h 89h 8Bh 8Ah back to defaults$'
t34	db	'T34 8Ch SEND MEASURE END off$'
t35	db	'T35 90h REAL TIME AFFECTION off$'
t36	db	'T36 95h then 94h CLOCK TO HOST off$'
t37	db	'T37 97h then 96h EXCLUSIVE TO HOST off$'
t38	db	'T38 B9h clear PROGRAM CHANGE table$'
t39	db	'T39 BAh clear record counter$'
t40	db	'T40 E4h 6, E6h 4 measure of 24 MIDI clocks$'
t41	db	'T41 E7h 30h CLOCK TO HOST rate$'
t42	db	'T42 20h stand-by, then 03h MIDI CONTINUE$'
t43	db	'T43 tempo 50 (E0h 32h) while recording$'
t44	db	'T44 timebase 192 (C8h) while recording$'
t45	db	'T45 2Ah record while playing, no tracks$'
t46	db	'T46 host not reading, MIDI IN fills the buffer$'
t47	db	'T47 40 notes held, then ALL NOTES OFF$'
t48	db	'T48 200 EXCLUSIVEs to MIDI OUT (see mpuloop.py)$'
l_22	db	'  22h  :$'
l_22w	db	'  22h..:$'
l_20	db	'  20h  :$'
l_20w	db	'  20h..:$'
l_02	db	'  02h  :$'
l_wait	db	'  wait :$'
l_ab	db	'  ABh  :$'
l_11	db	'  11h  :$'
l_data	db	'  data :$'
l_3f	db	'  3Fh  :$'
l_b9	db	'  B9h  :$'
l_ba	db	'  BAh  :$'
l_03	db	'  03h  :$'
l_2a	db	'  2Ah..:$'
l_15	db	'  15h  :$'
l_22s	db	'  22h, not read, then read:$'

; ---- scan: read the status port of each address, write nothing ----
; An idle MPU reads with bit 6 (DRR) = 0 and bit 7 (DSR) = 1; nothing on
; the bus usually reads FFh.
scan:
	mov	dx,msg_scan
	call	puts
	mov	bl,0C0h
.s:	mov	al,bl
	call	puthex
	mov	dx,msg_d2h
	call	puts
	mov	dh,bl
	mov	dl,0D2h
	in	al,dx
	push	ax
	call	puthex
	pop	ax
	and	al,0C0h
	cmp	al,80h
	jne	.n
	mov	dx,msg_maybe
	call	puts
.n:	mov	dx,msg_crlf
	call	puts
	add	bl,4
	jnz	.s
	jmp	exit

; gethex: next char at SI as a hex digit -> AL (0-15)
gethex:
	lodsb
	cmp	al,'9'
	jbe	.d
	and	al,0DFh
	sub	al,7
.d:	sub	al,'0'
	and	al,0Fh
	ret

; ---- MPU access ----

; poll: if the MPU has a byte, read it into the buffer
poll:
	push	ax
	push	dx
	mov	dx,[statp]
	in	al,dx
	test	al,DSR
	jnz	.no
	mov	dx,[datap]
	in	al,dx
	push	bx
	mov	bx,[bufn]
	cmp	bx,BUFMAX
	jae	.full
	mov	[buf+bx],al
	inc	word [bufn]
.full:	pop	bx
.no:	pop	dx
	pop	ax
	ret

; wrdy: wait until the MPU takes a byte, reading data meanwhile
wrdy:
	push	ax
	push	cx
	push	dx
	mov	cx,0
.w:	call	poll
	mov	dx,[statp]
	in	al,dx
	test	al,DRR
	jz	.go
	out	5Fh,al
	loop	.w
.go:	pop	dx
	pop	cx
	pop	ax
	ret

; cmd: send command AL
cmd:
	call	wrdy
	push	dx
	mov	dx,[statp]
	out	dx,al
	pop	dx
	ret

; dat: send data byte AL
dat:
	call	wrdy
	push	dx
	mov	dx,[datap]
	out	dx,al
	pop	dx
	ret

; waitms: wait about CX ms, reading data
waitms:
	push	ax
	push	cx
	jcxz	.e
.o:	push	cx
	mov	cx,600
.i:	call	poll
	out	5Fh,al
	loop	.i
	pop	cx
	loop	.o
.e:	pop	cx
	pop	ax
	ret

; ==== I: interrupt test ====
; The MPU's INT goes to one IR through J1 (IR3, IR5, IR6 or IR12). All four
; are hooked and counted, so the jumper need not be given. The PICs are
; edge triggered, so the handler reads every byte the MPU has.
; A byte left unread for about 0.3 ms (no interrupt came) is read by polling
; and counted apart. Part 2 is timed by the DOS clock.

RMASK	equ	0FFh
LATE	equ	200		; poll loops (about 0.3 ms) before reading by polling

itest:
	mov	dx,msg_ihead
	call	puts
	call	ihook
	mov	cx,50			; let an old latched request come and go
	call	iwait
	call	izero
	; -- part 1: 10 resets, each answered by ACK FE --
	mov	dx,msg_ipart1
	call	puts
	mov	cx,10
.a:	push	cx
	mov	al,0FFh
	call	icmd
	mov	cx,50
	call	iwait
	pop	cx
	loop	.a
	call	idrain
	call	ireport
	; -- part 2: UART mode, 20 s of MIDI IN, echoed to MIDI OUT --
	mov	dx,msg_ipart2
	call	puts
	call	izero
	mov	al,3Fh
	call	icmd
	mov	cx,50
	call	iwait
	call	idrain
	mov	byte [echo],1
	mov	word [logn],0
	mov	ah,2Ch			; DOS time: DH = seconds
	int	21h
	mov	[lastsec],dh
	mov	byte [secs],0
.u:	mov	cx,10
	call	iwait
	mov	ah,06h			; key pressed? (no Ctrl-C check)
	mov	dl,0FFh
	int	21h
	jnz	.ue
	mov	ah,2Ch
	int	21h
	cmp	dh,[lastsec]
	je	.u
	mov	[lastsec],dh
	inc	byte [secs]
	cmp	byte [secs],20
	jb	.u
.ue:	mov	byte [echo],0
	mov	al,0FFh			; back to intelligent mode
	call	icmd
	mov	cx,50
	call	iwait
	call	idrain
	call	ireport
	mov	dx,msg_ilog
	call	puts
	mov	si,logb
	mov	cx,[logn]
	call	hexline
	call	iunhook
	mov	dx,msg_iend
	call	puts
	jmp	exit

; ihook: hook INT 0Bh, 0Dh, 0Eh, 14h and Ctrl-C, unmask IR3/5/6/7, IR12
ihook:
	mov	ax,2523h		; Ctrl-C / STOP: ignore (DOS restores it)
	mov	dx,iret0
	int	21h
	mov	si,ivecs
	mov	di,iold
	mov	cx,4
.h:	push	cx
	lodsb				; vector number
	mov	[curir],al
	mov	ah,35h
	int	21h
	mov	[di],bx
	mov	[di+2],es
	add	di,4
	lodsw				; handler
	mov	dx,ax
	mov	al,[curir]
	mov	ah,25h
	int	21h
	pop	cx
	loop	.h
	push	cs
	pop	es
	cli
	in	al,02h
	mov	[imr0],al
	and	al,~(08h|20h|40h|80h)
	out	02h,al
	out	5Fh,al
	in	al,0Ah
	mov	[imr1],al
	and	al,~10h
	out	0Ah,al
	sti
	ret

iunhook:
	cli
	mov	al,[imr0]
	out	02h,al
	out	5Fh,al
	mov	al,[imr1]
	out	0Ah,al
	sti
	mov	si,ivecs
	mov	di,iold
	mov	cx,4
.u:	push	cx
	lodsb
	add	si,2
	push	ds
	mov	dx,[di]
	mov	ds,[di+2]
	mov	ah,25h
	int	21h
	pop	ds
	add	di,4
	pop	cx
	loop	.u
	ret

iret0:	iret

isr3:	push	ax
	mov	al,0
	jmp	short isr
isr5:	push	ax
	mov	al,1
	jmp	short isr
isr6:	push	ax
	mov	al,2
	jmp	short isr
isr12:	push	ax
	mov	al,3
isr:	push	bx
	push	cx
	push	dx
	push	ds
	push	cs
	pop	ds
	mov	[curir],al
	xor	bh,bh
	mov	bl,al
	shl	bx,1
	inc	word [icnt+bx]
	mov	cx,32
.d:	mov	dx,[statp]
	in	al,dx
	test	al,DSR
	jnz	.eoi
	mov	dx,[datap]
	in	al,dx
	call	rput
	inc	word [isrn]
	loop	.d
.eoi:	mov	al,20h
	cmp	byte [curir],3
	jne	.m
	out	08h,al			; slave EOI
	out	5Fh,al
	mov	al,0Bh			; slave ISR still busy?
	out	08h,al
	out	5Fh,al
	in	al,08h
	test	al,al
	jnz	.x
	mov	al,20h
.m:	out	00h,al			; master EOI
.x:	pop	ds
	pop	dx
	pop	cx
	pop	bx
	pop	ax
	iret

; rput: AL into the ring (interrupts off or in the handler)
rput:	push	bx
	mov	bx,[rhead]
	mov	[ring+bx],al
	inc	bx
	and	bx,RMASK
	mov	[rhead],bx
	pop	bx
	ret

izero:	cli
	xor	ax,ax
	mov	[icnt],ax
	mov	[icnt+2],ax
	mov	[icnt+4],ax
	mov	[icnt+6],ax
	mov	[isrn],ax
	mov	[polln],ax
	mov	[stale],ax
	mov	ax,[rhead]
	mov	[rtail],ax
	sti
	ret

; lpoll: read a byte by polling only if it has waited about 2 ms
lpoll:	push	ax
	push	dx
	cli
	mov	dx,[statp]
	in	al,dx
	test	al,DSR
	jnz	.no
	inc	word [stale]
	cmp	word [stale],LATE
	jb	.e
	mov	dx,[datap]
	in	al,dx
	call	rput
	inc	word [polln]
.no:	mov	word [stale],0
.e:	sti
	pop	dx
	pop	ax
	ret

; rtake: bytes from the ring: log them, and echo to MIDI OUT if [echo]
rtake:	push	ax
	push	bx
.t:	cli
	mov	bx,[rtail]
	cmp	bx,[rhead]
	je	.e
	mov	al,[ring+bx]
	inc	bx
	and	bx,RMASK
	mov	[rtail],bx
	sti
	mov	bx,[logn]
	cmp	bx,LOGMAX
	jae	.nl
	mov	[logb+bx],al
	inc	word [logn]
.nl:	cmp	byte [echo],0
	je	.t
	cmp	al,0FEh			; do not echo active sensing
	je	.t
	cmp	al,0F8h			; nor timing clock
	je	.t
	call	idat
	jmp	.t
.e:	sti
	pop	bx
	pop	ax
	ret

; iwait: wait about CX ms; late polling and taking from the ring
iwait:	push	cx
	jcxz	.e
.o:	push	cx
	mov	cx,600
.i:	call	lpoll
	out	5Fh,al
	loop	.i
	call	rtake
	pop	cx
	loop	.o
.e:	pop	cx
	ret

; idrain: read what is left (by polling) and take it
idrain:	push	cx
	mov	cx,20
	call	iwait
	pop	cx
	ret

; iwr: wait until the MPU takes a byte (no reading here: the handler reads)
iwr:	push	ax
	push	cx
	push	dx
	xor	cx,cx
.w:	mov	dx,[statp]
	in	al,dx
	test	al,DRR
	jz	.go
	call	lpoll
	out	5Fh,al
	loop	.w
.go:	pop	dx
	pop	cx
	pop	ax
	ret

icmd:	call	iwr
	push	dx
	mov	dx,[statp]
	out	dx,al
	pop	dx
	ret

idat:	call	iwr
	push	dx
	mov	dx,[datap]
	out	dx,al
	pop	dx
	ret

ireport:
	mov	si,irname
	mov	bx,icnt
	mov	cx,4
.r:	mov	dx,si
	call	puts
	add	si,12
	mov	ax,[bx]
	call	putdec
	add	bx,2
	loop	.r
	mov	dx,msg_crlf
	call	puts
	mov	dx,msg_isrn
	call	puts
	mov	ax,[isrn]
	call	putdec
	mov	dx,msg_polln
	call	puts
	mov	ax,[polln]
	call	putdec
	mov	dx,msg_crlf
	call	puts
	ret

; hexline: CX bytes at SI in hex, 24 a line
hexline:
	jcxz	.n
	xor	bx,bx
.b:	lodsb
	push	ax
	mov	dl,' '
	call	putc
	pop	ax
	call	puthex
	inc	bx
	cmp	bx,24
	jb	.c
	xor	bx,bx
	mov	dx,msg_cont
	call	puts
.c:	loop	.b
.n:	mov	dx,msg_crlf
	jmp	puts

; putdec: AX in decimal
putdec:	push	ax
	push	bx
	push	cx
	push	dx
	mov	bx,10
	xor	cx,cx
.d:	xor	dx,dx
	div	bx
	push	dx
	inc	cx
	test	ax,ax
	jnz	.d
.p:	pop	dx
	add	dl,'0'
	call	putc
	loop	.p
	pop	dx
	pop	cx
	pop	bx
	pop	ax
	ret

; ==== R1 / R2: is the MPU reset by the PC's reset (RESET0)? ====
rtest1:
	mov	al,3Fh			; UART mode, and leave it so
	call	cmd
	mov	cx,50
	call	waitms
	mov	dx,msg_r1
	call	puts
	call	clearbuf
	mov	ax,4C00h		; no reset at the end
	int	21h

; ---- L: read the status port in a loop (writes nothing) ----
lread:	mov	dx,msg_l
	call	puts
	mov	byte [lastv],0
.o:	mov	cx,0
.i:	mov	dx,[statp]
	in	al,dx
	cmp	al,[lastv]
	je	.s
	mov	[lastv],al
	push	ax
	push	cx
	mov	dl,' '
	call	putc
	call	puthex
	pop	cx
	pop	ax
.s:	loop	.i
	mov	ah,06h
	mov	dl,0FFh
	int	21h
	jz	.o
	mov	dx,msg_crlf
	call	puts
	jmp	exit

rtest2:
	mov	dx,msg_r2
	call	puts
	mov	al,[datap+1]
	call	puthex
	mov	dx,msg_d0h
	call	puts
	mov	dx,msg_r2st		; status as found
	call	puts
	mov	dx,[statp]
	in	al,dx
	call	puthex
	mov	dx,msg_crlf
	call	puts
	call	clearbuf
	mov	cx,20
	call	waitms
	mov	dx,msg_r2old
	call	show
	mov	dx,msg_r2note		; a note: heard only in UART mode
	call	puts
	mov	si,rnote
	mov	cx,3
.n1:	lodsb
	call	dat
	loop	.n1
	mov	cx,600
	call	waitms
	mov	cx,3
.n2:	lodsb
	call	dat
	loop	.n2
	call	clearbuf
	mov	dx,msg_r2key
	call	puts
	mov	ah,2Ch			; 10 s by the DOS clock
	int	21h
	mov	[lastsec],dh
	mov	byte [secs],0
.k:	mov	cx,10
	call	waitms
	mov	ah,06h
	mov	dl,0FFh
	int	21h
	jnz	.ke
	mov	ah,2Ch
	int	21h
	cmp	dh,[lastsec]
	je	.k
	mov	[lastsec],dh
	inc	byte [secs]
	cmp	byte [secs],10
	jb	.k
.ke:	; count the bytes that are not active sensing
	xor	ax,ax
	mov	si,buf
	mov	cx,[bufn]
	jcxz	.c2
.c:	cmp	byte [si],0FEh
	je	.c1
	inc	ax
.c1:	inc	si
	loop	.c
.c2:	push	ax
	mov	dx,msg_r2in
	call	show
	pop	ax
	mov	dx,msg_r2un
	test	ax,ax
	jnz	.v
	mov	dx,msg_r2rs
.v:	call	puts
	mov	al,0FFh			; leave it in intelligent mode
	call	cmd
	mov	cx,50
	call	waitms
	mov	al,0FFh
	call	cmd
	mov	cx,100
	call	waitms
	jmp	exit

msg_l	db	'L: reading the status port E0D2h (or P=) until a key. Values when they change:',13,10,'$'
lastv	db	0
rnote	db	90h,3Ch,64h,80h,3Ch,00h

msg_ihead db	'I: interrupt test. IR3 = J1 INT0, IR5 = INT1, IR6 = INT2, IR12 = INT5.',13,10,'$'
msg_ipart1 db	'Part 1: 10 x FFh (each answered by ACK FE)',13,10,'$'
msg_ipart2 db	'Part 2: UART mode for 20 s (a key stops it). Play the MIDI keyboard;',13,10
	db	'        each byte is echoed to MIDI OUT (not FE, F8).',13,10,'$'
msg_ilog db	'  First bytes from MIDI IN:$'
msg_iend db	'(Interrupts working: the IR of J1 counts, polling 0.',13,10
	db	' INT not driven: all IR 0, every byte read by polling.)',13,10,'$'
irname	db	'  IR3:     $'
	db	'  IR5:     $'
	db	'  IR6:     $'
	db	'  IR12:    $'
msg_isrn db	'  Bytes read in the interrupt: $'
msg_polln db	'   by polling (no interrupt): $'
msg_r1	db	'R1: the MPU is now in UART mode and is left so.',13,10
	db	'    Press the reset button of the PC, boot again, then run MPUTEST R2.',13,10,'$'
msg_r2	db	'MPUTEST 6 R2 - was the MPU reset by the reset button? MPU at $'
msg_r2st db	'  Status before anything: $'
msg_r2old db	'  Bytes waiting:$'
msg_r2note db	'  Note C4 on channel 1 through the data port (heard only in UART mode).',13,10,'$'
msg_r2key db	'  Play the MIDI keyboard for 10 s (a key stops it)...',13,10,'$'
msg_r2in db	'  From MIDI IN:$'
msg_r2un db	'  => MIDI data came: the MPU stayed in UART mode. It was NOT reset.',13,10,'$'
msg_r2rs db	'  => No MIDI data: the MPU was reset (or the keyboard sent nothing).',13,10,'$'

ivecs	db	0Bh
	dw	isr3
	db	0Dh
	dw	isr5
	db	0Eh
	dw	isr6
	db	14h
	dw	isr12
iold	dd	0,0,0,0
imr0	db	0
imr1	db	0
curir	db	0
echo	db	0
lastsec	db	0
secs	db	0
icnt	dw	0,0,0,0
isrn	dw	0
polln	dw	0
stale	dw	0
rhead	dw	0
rtail	dw	0
LOGMAX	equ	96
logn	dw	0
logb	times LOGMAX db 0
ring	times 256 db 0

; ---- M: play clicks through track 1 ----
BEATS	equ	64

music:
	mov	dx,msg_music
	call	puts
	; GM SYSTEM ON, so that channel 10 is the drum part
	mov	al,0DFh
	call	cmd
	mov	si,gm_on
.gm:	lodsb
	call	dat
	cmp	al,0F7h
	jne	.gm
	mov	cx,300
	call	waitms
	mov	al,0E0h			; tempo 120
	call	cmd
	mov	al,120
	call	dat
	mov	al,0ECh			; active tracks: track 1
	call	cmd
	mov	al,1
	call	dat
	mov	al,0B8h			; clear play counters
	call	cmd
	mov	cx,20
	call	waitms
	call	clearbuf
	mov	word [beat],0
	mov	byte [phase],0
	mov	al,0Ah			; MIDI START, start play
	call	cmd
.l:	call	rdbyte
	jc	.tmo
	cmp	al,0F0h			; track 1 data request
	je	.req
	cmp	al,0FCh			; ALL END
	je	.done
	jmp	.l
.req:	mov	bx,[beat]
	cmp	bx,BEATS
	jae	.eot
	cmp	byte [phase],0
	jne	.off
	xor	al,al			; NOTE ON: timing 0 for the first, then 110
	or	bx,bx
	jz	.t
	mov	al,110
.t:	call	dat
	mov	al,99h
	call	dat
	call	clicknote
	call	dat
	mov	al,ah			; velocity
	call	dat
	mov	byte [phase],1
	jmp	.l
.off:	mov	al,10			; NOTE OFF 10 clocks later (120 per beat)
	call	dat
	mov	al,99h
	call	dat
	call	clicknote
	call	dat
	xor	al,al
	call	dat
	mov	byte [phase],0
	inc	word [beat]
	jmp	.l
.eot:	xor	al,al			; end of track
	call	dat
	mov	al,0FCh
	call	dat
	jmp	.l
.tmo:	mov	dx,msg_mtmo
	call	puts
	jmp	.stop
.done:	mov	dx,msg_mdone
	call	puts
.stop:	mov	al,05h			; MIDI STOP, stop play
	call	cmd
	mov	cx,50
	call	waitms
	mov	al,0FFh
	call	cmd
	mov	cx,100
	call	waitms
	jmp	exit

; clicknote: AL = key, AH = velocity for beat [beat]: high wood block
; loud on the first beat of each bar of 4, low wood block otherwise
clicknote:
	test	byte [beat],3
	jnz	.lo
	mov	ax,7F4Ch		; AH = 127, AL = 76 high wood block
	ret
.lo:	mov	ax,644Dh		; AH = 100, AL = 77 low wood block
	ret

; rdbyte: wait up to about 5 s for a byte from the MPU; AL = byte, CF = 1
; on time out
rdbyte:
	push	cx
	push	dx
	mov	dx,[statp]
.o:	xor	cx,cx
.w:	in	al,dx
	test	al,DSR
	jz	.got
	out	5Fh,al
	loop	.w
	dec	byte [rdtry]
	jnz	.o
	mov	byte [rdtry],60
	stc
	jmp	.e
.got:	mov	byte [rdtry],60
	mov	dx,[datap]
	in	al,dx
	clc
.e:	pop	dx
	pop	cx
	ret

; xflood: send 200 EXCLUSIVEs F0 7D 02 nn mm F7 (nn mm = number, low 7
; bits first) with $DF, about 2 ms apart, reading data meanwhile
xflood:
	push	bx
	push	cx
	xor	bx,bx
.x:	mov	al,0DFh
	call	cmd
	mov	al,0F0h
	call	dat
	mov	al,7Dh
	call	dat
	mov	al,02h
	call	dat
	mov	al,bl
	and	al,7Fh
	call	dat
	mov	ax,bx
	mov	cl,7
	shr	ax,cl
	call	dat
	mov	al,0F7h
	call	dat
	mov	cx,2
	call	waitms
	inc	bx
	cmp	bx,200
	jb	.x
	pop	cx
	pop	bx
	ret

; sleepms: wait about CX ms without reading the MPU
sleepms:
	push	ax
	push	cx
	jcxz	.e
.o:	push	cx
	mov	cx,600
.i:	out	5Fh,al
	out	5Fh,al
	loop	.i
	pop	cx
	loop	.o
.e:	pop	cx
	pop	ax
	ret

clearbuf:
	mov	word [bufn],0
	ret

; show: print label DX and the bytes read so far, then clear
show:
	call	puts
	mov	si,buf
	mov	cx,[bufn]
	jcxz	.nl
	xor	bx,bx
.b:	lodsb
	push	ax
	mov	dl,' '
	call	putc
	pop	ax
	call	puthex
	inc	bx
	cmp	bx,24
	jb	.c
	xor	bx,bx
	mov	dx,msg_cont
	call	puts
.c:	loop	.b
.nl:	mov	dx,msg_crlf
	call	puts
	call	clearbuf
	ret

; ---- DOS output ----

; Output goes to standard output (handle 1) and standard error (handle 2),
; so the screen shows the progress even with  MPUTEST > RESULT.TXT

; puts: write the '$'-terminated string at DX
puts:	push	ax
	push	bx
	push	cx
	push	di
	mov	di,dx
	xor	cx,cx
.l:	cmp	byte [di],'$'
	je	.w
	inc	di
	inc	cx
	jmp	.l
.w:	call	write2
	pop	di
	pop	cx
	pop	bx
	pop	ax
	ret

; putc: write the character in DL
putc:	push	ax
	push	cx
	push	dx
	mov	[chbuf],dl
	mov	dx,chbuf
	mov	cx,1
	call	write2
	pop	dx
	pop	cx
	pop	ax
	ret

; write2: write CX bytes at DX to handles 1 and 2
write2:	jcxz	.e
	push	ax
	push	bx
	mov	bx,1
	mov	ah,40h
	int	21h
	mov	bx,2
	mov	ah,40h
	int	21h
	pop	bx
	pop	ax
.e:	ret

puthex:	push	ax
	push	cx
	mov	ah,al
	mov	cl,4
	shr	al,cl
	call	.d
	mov	al,ah
	and	al,0Fh
	call	.d
	pop	cx
	pop	ax
	ret
.d:	add	al,'0'
	cmp	al,'9'
	jbe	.p
	add	al,7
.p:	mov	dl,al
	jmp	putc

msg_title db	'MPUTEST 6 - MPU-401 MIDI IN / recording test, MPU at $'
msg_d0h	db	'D0h',13,10,'$'
msg_d2h	db	'D2h: $'
msg_scan db	'Status port of each address (MPU idle: 8xh-Bxh, bit 6 = 0)',13,10,'$'
msg_maybe db	'  <- maybe an MPU$'
msg_nompu db	'No answer from the MPU.',13,10,'$'
msg_cont db	13,10,'        $'
msg_crlf db	13,10,'$'
msg_full db	'FULL TEST (T1-T48)',13,10,'$'
full	db	0
iflag	db	0
rflag	db	0
xonly	db	0
mflag	db	0
phase	db	0
rdtry	db	60
beat	dw	0
gm_on	db	0F0h,7Eh,7Fh,09h,01h,0F7h
msg_music db	'M: 64 wood block clicks on channel 10 at tempo 120 (track 1).',13,10
	db	'   First to last click should take 31.5 s (63 beats x 0.5 s).',13,10,'$'
msg_mdone db	'   Done (ALL END from the MPU).',13,10,'$'
msg_mtmo db	'   The MPU stopped asking for track data (time out).',13,10,'$'

datap	dw	0E0D0h
statp	dw	0E0D2h
chbuf	db	0
bufn	dw	0
buf:
