/*
 * Boot program for the other disks of a software RAID (UEFI, x86_64).
 *
 * install_mfsbsd_img_to_sda.sh writes the system to one disk of the RAID. The
 * firmware may start from another one, so this program takes the place of GRUB
 * in the EFI partitions of all the others. It looks for an EFI partition with
 * the loader of FreeBSD (MfsBSD, or what gozfs.sh installed) and starts it. If
 * there is none, it starts the old loader, saved as linux.efi in the directory
 * this program was started from.
 *
 * clang --target=x86_64-unknown-windows -Os -ffreestanding -fshort-wchar \
 *   -mno-red-zone -fno-stack-protector -mno-stack-arg-probe -nostdlib \
 *   -fuse-ld=lld -Wl,-entry:efi_main -Wl,-subsystem:efi_application \
 *   -Wl,-Brepro -o chainefi.efi chainefi.c
 */

typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
typedef unsigned long long u64;
typedef u64 status;
typedef void *handle;
typedef struct { u32 a; u16 b, c; u8 d[8]; } guid;
typedef struct { u8 type, sub, len[2]; } devpath;

struct file {
	u64 rev;
	status (*open)(struct file *, struct file **, const u16 *, u64 mode, u64 attr);
	status (*close)(struct file *);
	void *remove;
	status (*read)(struct file *, u64 *, void *);
	void *write, *getpos;
	status (*setpos)(struct file *, u64);
};
struct fs { u64 rev; status (*openvol)(struct fs *, struct file **); };
struct loaded { u32 rev; handle parent; void *st; handle device; devpath *path; };
struct conout { void *reset; status (*print)(struct conout *, const u16 *); };

struct boot {
	u8 hdr[24];
	void *tpl[2];
	void *mem1[3];
	status (*alloc)(u32 type, u64 size, void **);
	status (*free)(void *);
	void *event[6];
	void *proto1[3];
	status (*protocol)(handle, const guid *, void **);
	void *proto2[5];
	status (*load)(u8, handle, devpath *, void *, u64, handle *);
	status (*start)(handle, u64 *, u16 **);
	void *image[3];
	void *misc[3];
	status (*connect)(handle, handle *, devpath *, u8);
	void *proto3[5];
	status (*handles)(u32 how, const guid *, void *, u64 *, handle **);
};
struct system { u8 hdr[24]; u16 *vendor; u32 rev; handle ih; void *in; handle oh; struct conout *out; handle eh; void *err; void *rt; struct boot *bs; };

static const guid g_loaded = { 0x5b1b31a1, 0x9562, 0x11d2, { 0x8e, 0x3f, 0, 0xa0, 0xc9, 0x69, 0x72, 0x3b } };
static const guid g_path = { 0x09576e91, 0x6d3f, 0x11d2, { 0x8e, 0x39, 0, 0xa0, 0xc9, 0x69, 0x72, 0x3b } };
static const guid g_fs = { 0x964e5b22, 0x6459, 0x11d2, { 0x8e, 0x39, 0, 0xa0, 0xc9, 0x69, 0x72, 0x3b } };

/*
 * The loader of FreeBSD has "FreeBSD vinum" in its list of partition types. The
 * F is missing here, or this program would find itself on a third disk.
 */
static const char bsd[] = "?reeBSD vinum";
/* the script knows this program by this text */
const volatile char magic[] = "click0 chain";

/* not empty: shim does not start a program with an empty section */
static struct boot *bs = (struct boot *)1;

static u32 path_size(const devpath *p)
{
	const u8 *q = (const u8 *)p;

	while (((const devpath *)q)->type != 0x7f)
		q += ((const devpath *)q)->len[0] | ((const devpath *)q)->len[1] << 8;
	return q - (const u8 *)p;
}

/* Does this file have the text of the FreeBSD loader in it? */
static int is_bsd(handle dev, const u16 *name)
{
	struct fs *fs;
	struct file *root, *f;
	char *buf;
	u64 n, have = 0;
	int found = 0;

	if (bs->protocol(dev, &g_fs, (void **)&fs) || fs->openvol(fs, &root))
		return 0;
	if (!root->open(root, &f, name, 1, 0)) {
		if (!bs->alloc(2, 65536 + sizeof(bsd), (void **)&buf)) {
			for (;;) {
				u64 i, k;

				n = 65536;
				if (f->read(f, &n, buf + have) || !n)
					break;
				have += n;
				for (i = 0; !found && i + sizeof(bsd) - 1 <= have; i++) {
					for (k = buf[i] == 'F'; k && k < sizeof(bsd) - 1 && buf[i + k] == bsd[k]; k++)
						;
					found = k == sizeof(bsd) - 1;
				}
				if (found)
					break;
				/* the text may be in two pieces */
				k = have < sizeof(bsd) - 2 ? have : sizeof(bsd) - 2;
				for (i = 0; i < k; i++)
					buf[i] = buf[have - k + i];
				have = k;
			}
			bs->free(buf);
		}
		f->close(f);
	}
	root->close(root);
	return found;
}

/* Start file dir + name (dir_len characters of dir) from partition dev */
static void run(handle self, handle dev, const u16 *dir, u32 dir_len, const u16 *name)
{
	devpath *dp;
	handle img;
	u8 *p;
	u16 *s;
	u32 n, i, len = 0;

	while (name[len])
		len++;
	if (bs->protocol(dev, &g_path, (void **)&dp))
		return;
	n = path_size(dp);
	if (bs->alloc(2, n + 4 + (dir_len + len + 1) * 2 + 4, (void **)&p))
		return;
	for (i = 0; i < n; i++)
		p[i] = ((u8 *)dp)[i];
	i = 4 + (dir_len + len + 1) * 2;
	p[n] = 4;		/* media, file path */
	p[n + 1] = 4;
	p[n + 2] = i;
	p[n + 3] = i >> 8;
	s = (u16 *)(p + n + 4);
	for (i = 0; i < dir_len; i++)
		*s++ = dir[i];
	for (i = 0; i <= len; i++)
		*s++ = name[i];
	((u8 *)s)[0] = 0x7f;	/* end */
	((u8 *)s)[1] = 0xff;
	((u8 *)s)[2] = 4;
	((u8 *)s)[3] = 0;
	if (!bs->load(0, self, (devpath *)p, 0, 0, &img))
		bs->start(img, 0, 0);
}

status efi_main(handle self, struct system *st)
{
	static const u16 *const names[] = { L"\\EFI\\BOOT\\BOOTX64.EFI", L"\\EFI\\freebsd\\loader.efi" };
	struct loaded *me;
	handle *h;
	u64 n, i;
	u32 k;

	bs = st->bs;
	(void)magic[0];
	st->out->print(st->out, L"RAID disk: looking for the disk with the system...\r\n");
	if (bs->protocol(self, &g_loaded, (void **)&me))
		return 0x8000000000000000ULL | 14;

	/* A fast start of the firmware may leave the other disks out */
	if (!bs->handles(0, 0, 0, &n, &h)) {
		for (i = 0; i < n; i++)
			bs->connect(h[i], 0, 0, 1);
		bs->free(h);
	}
	if (!bs->handles(2, &g_fs, 0, &n, &h)) {
		for (i = 0; i < n; i++)
			for (k = 0; k < 2; k++)
				if (h[i] != me->device && is_bsd(h[i], names[k])) {
					st->out->print(st->out, L"found\r\n");
					run(self, h[i], names[k], 0, names[k]);
				}
		bs->free(h);
	}

	st->out->print(st->out, L"not found, starting the old system of this disk\r\n");
	if (me->path && me->path->type == 4 && me->path->sub == 4) {
		const u16 *s = (const u16 *)(me->path + 1);

		for (i = k = 0; s[i]; i++)
			if (s[i] == '\\')
				k = i + 1;
		run(self, me->device, s, k, L"linux.efi");
	}
	return 0x8000000000000000ULL | 14;
}
