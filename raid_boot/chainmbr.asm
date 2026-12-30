; Boot code for the other disks of a software RAID (BIOS).
;
; install_mfsbsd_img_to_sda.sh writes the system to one disk of the RAID. The
; BIOS may start from another one, so this code goes into the first 440 bytes
; of all the others. It looks for the disk with the system and starts it:
;   1. the disk with the signature SIG at byte 440 of its first sector;
;   2. otherwise the first disk with boot code other than this one:
;      gozfs.sh writes a new first sector, without the signature.
; The partition table of the disk is not touched.
;
; nasm -f bin -o chainmbr.bin chainmbr.asm

	bits 16
	org 0x600

BUF	equ 0x7c00		; the BIOS loads the first sector to this address
LAST	equ 0x8f		; look at up to 16 disks

start:
	cli
	xor ax, ax
	mov ss, ax
	mov sp, BUF
	mov ds, ax
	mov es, ax
	sti
	cld
	mov si, BUF		; make room for the next boot code
	mov di, start
	mov cx, 256
	rep movsw
	jmp 0:main

main:
	mov si, msg_look
	call print

	mov dl, 0x80		; 1. the signature
.sig:
	call read
	jc .sig_next
	mov eax, [BUF + 440]
	cmp eax, [sig]
	je boot
.sig_next:
	inc dl
	cmp dl, LAST
	jbe .sig

	mov dl, 0x80		; 2. any other disk with boot code
.any:
	call read
	jc .any_next
	cmp byte [BUF], 0
	je .any_next
	mov si, magic		; the same code, on this disk too
	mov di, BUF + (magic - start)
	mov cx, magic_len
	repe cmpsb
	jne boot
.any_next:
	inc dl
	cmp dl, LAST
	jbe .any

	mov si, msg_none
	call print
	int 0x18		; the BIOS goes on with the next device
halt:
	hlt
	jmp halt

boot:
	mov si, msg_ok
	call print
	jmp 0:BUF		; dl is the number of that disk

; read the first sector of disk dl to BUF; carry: no disk, error or no 55 AA
read:
	mov byte [tries], 3
.again:
	mov word [dap], 16
	mov word [dap + 2], 1
	mov si, dap
	mov ah, 0x42
	push dx
	int 0x13
	pop dx
	jnc .done
	xor ah, ah		; reset, then try again
	push dx
	int 0x13
	pop dx
	dec byte [tries]
	jnz .again
	stc
	ret
.done:
	cmp word [BUF + 510], 0xaa55
	jne .bad
	clc
	ret
.bad:
	stc
	ret

print:
	push dx
.next:
	lodsb
	test al, al
	jz .end
	mov ah, 0x0e
	mov bx, 7
	int 0x10
	jmp .next
.end:
	pop dx
	ret

msg_look db "RAID disk: looking for the disk with the system... ", 0
msg_ok	db "found", 13, 10, 0
msg_none db "not found", 13, 10, 0
magic	db "click0 chain"
magic_len equ $ - magic
tries	db 0
	align 4
dap	dw 16, 1, BUF, 0
	dd 0, 0

	times 436 - ($ - $$) db 0
sig	dd 0x5346424d		; replaced by the script: the signature of the disk
