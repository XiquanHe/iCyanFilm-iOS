"""Local-only PTP/IP compatibility tests. No camera, secret or user photo needed."""

import argparse
import ctypes as ct
import json
import os
from pathlib import Path
import socket
from struct import pack, unpack, unpack_from
import subprocess
import sys
import tempfile
import threading
import time

GUID = "12345678-1234-5678-9abc-112233445566"
PHOTO = b"II*\x00" + bytes(range(251)) * 12345
FRAME = b"\xff\xd8\xff\xe0" + b"\x00" * 2345 + b"\xff\xd9"
OK = 0x2001
CARD1, CARD2 = 0x00010001, 0x00020001
RAW, JPEG, NEW = 0xF0012000, 0xF0012001, 0xF0012002
MODE, POWER, LEFT = 0x500E, 0x5001, 0xD1F1
PREVIEW_SIZE = 0xD1AC
ISO, WB, EV, AV, TV, ISO_EX, TV_EX = 0x500F, 0x5005, 0x5010, 0x5007, 0x500D, 0xD0B4, 0xD100
TYPES = {2:"B",3:"h",4:"H",6:"I"}


def text(s):
    data = (s + "\x00").encode("utf-16-le")
    return bytes([len(data) // 2]) + data


def array(items, kind="I"):
    return pack("<I" + kind * len(items), len(items), *items)


def packet(kind, data=b""):
    return pack("<II", len(data) + 8, kind) + data


def receive(sock, n):
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n-len(buf))
        if not chunk:
            raise EOFError
        buf += chunk
    return bytes(buf)


def parse(sock, expected):
    length, kind = unpack("<II", receive(sock, 8))
    assert kind == expected, (kind, expected)
    return receive(sock, length-8)


def respond(sock, tx, data=None, code=OK, param=None):
    payload = b""
    if data is not None:
        # Include a ping in between data packets, as some bodies do.
        payload = (packet(9, pack("<IQ", tx, len(data))) +
                   packet(10, pack("<I", tx) + data[:3]) +
                   packet(13) +
                   packet(12, pack("<I", tx) + data[3:]))
    payload += packet(7, pack("<HI", code, tx) + (b"" if param is None else pack("<I", param)))
    # TCP segmentation can separate length and operation fields.
    sock.sendall(payload[:5])
    sock.sendall(payload[5:])
    if data is not None:
        assert parse(sock, 14) == b""


class Body(threading.Thread):
    def __init__(self, mode, port=0, sample=None):
        super().__init__(daemon=True)
        self.mode = mode
        self.demo = sample is not None
        self.frame = sample if self.demo else FRAME
        self.photo = sample if self.demo else PHOTO
        self.fail = None
        self.shots = 0
        self.pieces = 0
        self.closed = False
        self.live = False
        self.app_mode = False
        self.calls = []
        self.thumb_ids = []
        self.writes = []
        self.size_busy = 0
        self.deletes = []
        self.confirmed_cards = []
        self.removed = set()
        self.version = 0
        self.locked = mode=="locked"
        self.readonly_card = mode=="card_readonly"
        # (numeric type, value, writable, choices); tuples describe a range.
        self.fields = {
            MODE:(4,1,False,[]), POWER:(2,85,False,[]), LEFT:(6,31,False,[]),
            PREVIEW_SIZE:(2,2,True,[1,2,3]),
            ISO:(4,250,True,[100,200,250,400,800,1600,3200,6400]),
            WB:(4,2,True,[2,4,5,6,7,0x8010,0x8011,0x8012,0x8013,0x8016]),
            EV:(3,0,True,(-3000,3000,500)), AV:(4,280,True,[180,200,280,400,560,800,1100,1600]),
            TV_EX:(6,65536+125,True,[65536+d for d in (60,125,250,500,1000)]+[0xffffffff,0xfffffffd])
        }
        if mode=="size_absent": del self.fields[PREVIEW_SIZE]
        if mode=="size_readonly": self.fields[PREVIEW_SIZE]=(2,2,False,[1,2,3])
        if mode=="size_wrong_type": self.fields[PREVIEW_SIZE]=(4,2,True,[1,2,3])
        if mode=="size_range": self.fields[PREVIEW_SIZE]=(2,2,True,(1,3,1))
        if mode=="size_subset": self.fields[PREVIEW_SIZE]=(2,2,True,[1,2])
        if mode=="size_original_three": self.fields[PREVIEW_SIZE]=(2,3,True,[1,2,3])
        if mode=="keepalive_ready": del self.fields[POWER]
        if mode=="standard_tv":
            del self.fields[TV_EX]
            self.fields[TV]=(6,80,True,[40,80,100,200])
            self.fields[ISO]=(4,250,False,[])
            self.fields[ISO_EX]=(6,250,True,[100,250,400,128000])
        if mode=="bad_descriptor":
            self.fields[EV]=(3,0,True,(-1000,1000,0))
            self.fields[ISO]=(4,200,True,(0,65535,1))
        if mode=="invalid_power":
            self.fields[POWER]=(2,255,False,[])
            self.fields[LEFT]=(6,0xffffffff,False,[])
        self.expected_disconnect = False
        self.server = socket.socket()
        self.server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.server.bind(("127.0.0.1", port))
        self.server.listen(2)
        self.server.settimeout(None if self.demo else 4)
        self.port = self.server.getsockname()[1]
        self.start()

    def accept(self):
        sock = self.server.accept()[0]
        sock.settimeout(180 if self.demo else 4)
        sock.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1)
        return sock

    def run(self):
        try:
            with self.server, self.accept() as cmd:
                hello = parse(cmd, 1)
                assert self.demo or hello[:16].hex() == GUID.replace("-", "")
                assert hello[16:-4].decode("utf-16-le") == "iCyan Film\x00"
                assert unpack("<I",hello[-4:])[0] == 0x10000
                if self.mode == "denied":
                    cmd.sendall(packet(5, pack("<I",1)))
                    return
                cmd.sendall(packet(2,pack("<I",51) + b"g"*16 + "NIKON\0".encode("utf-16-le") + pack("<I",0x10000)))
                with self.accept() as evt:
                    assert parse(evt,3) == pack("<I",51)
                    evt.sendall(packet(4)+packet(13))
                    assert parse(evt,14) == b""
                    self.commands(cmd,evt)
        except (EOFError,ConnectionResetError,BrokenPipeError) as e:
            if not self.expected_disconnect and not self.demo:
                self.fail = e
        except BaseException as e:
            self.fail = e

    def commands(self,cmd,evt):
        seq = 0
        modern = self.mode != "basic"
        pending_card=None
        while not self.closed:
            query = parse(cmd,6)
            phase,op,tx = unpack_from("<IHI",query)
            args = unpack("<"+"I"*((len(query)-10)//4),query[10:])
            assert tx == seq
            seq += 1
            assert phase == (2 if op==0x1016 else 1 if op in {0x1002,0x1003,0x100B,0x9435,0x9201,0x9202,0x90C8,0x9207,0x100E} else 3)
            self.calls.append(op)
            data,code,param = None,OK,None
            if op == 0x1002:
                assert args == (1,) and tx == 0
            elif op == 0x1001:
                ops = [0x1004,0x1007,0x1008,0x1009,0x100A]
                ops += [0x9435,0x9439,0x101B,0x1015] if modern else [0x100E]
                if modern:
                    ops.extend([0x1014,0x1005,0x100B])
                    if self.mode!="readonly": ops.append(0x1016)
                properties = [p for p in self.fields if p<0xD000] if modern else []
                model = "NIKON Z 6_3" if modern else "NIKON D5300"
                if self.demo: model+=" [TEST]"
                data = (pack("<HIH",100,10,110) + text("Nikon") + pack("<H",0) + array(ops,"H") +
                        array([]) + array([0xD1A4]+properties,"H") + array([]) + array([]) +
                        text("NIKON CORPORATION") + text(model) + text("1.00") + text("test"))
            elif op == 0x9435:
                assert modern and args == (int(not self.app_mode),)
                self.app_mode = bool(args[0])
            elif op == 0x9439:
                assert self.app_mode and args in [(9,),(13,)]
                data = array([0x9201,0x9202,0x9428,0x9203,0x9207,0x9209,0x90C8,0x90C4] if args==(9,) else
                             [k for k in self.fields if k>=0xD000]+[0x1D123])
            elif op in {0x1004,0x9209}:
                assert modern == (op==0x9209)
                data = array([CARD1,CARD2,0x30000])
            elif op == 0x1005:
                assert modern and args[0] in (CARD1,CARD2)
                data = pack("<HHHQQI",4,3,int(self.readonly_card),10000000,4000000,31)+text("SD")+text("IMAGES")
            elif op == 0x1007:
                assert args[1:] == (0,0)
                if args[0]==0xffffffff:
                    if self.demo:
                        handles=list(range(JPEG,JPEG+4+self.shots))
                    elif self.mode=="preview_empty":
                        handles=[0,0xffffffff,0xffff0001]
                    elif self.mode=="preview_sparse":
                        handles=[0,0xffff0001,13,13,12,10,9,8,7,6]
                    elif self.mode=="preview_many":
                        handles=[0xffffffff,RAW,JPEG,0xffff0001]+list(range(50000))
                    else:
                        handles=[5,RAW,JPEG,6]+([NEW] if self.shots else [])
                elif self.demo:
                    handles=list(range(JPEG,JPEG+4+self.shots)) if args[0]==CARD1 else []
                elif args[0]==CARD1:
                    handles=[5,RAW]+([NEW] if self.shots else [])
                else:
                    assert args[0]==CARD2
                    handles=[6,JPEG,RAW]
                if self.mode=="mixed" and args[0]==CARD2:
                    handles.extend([0,0xffff0001,0xffffffff,6,7,8,9,10,11,12,13])
                data=array([h for h in handles if h not in self.removed])
                if self.mode=="preview_busy" and args[0]==0xffffffff:
                    code,data=0x2019,None
                if self.mode=="preview_slow" and args[0]==0xffffffff:
                    time.sleep(0.32)
                if pending_card is not None:
                    assert args[0]==pending_card
                    self.confirmed_cards.append(pending_card)
                    pending_card=None
                    if self.mode=="delete_verify_busy":
                        code,data=0x2019,None
                    elif self.mode=="delete_verify_short":
                        data=pack("<II",2,6)
                    elif self.mode=="delete_verify_large":
                        data=pack("<I",1000000)+pack("<I",6)*1000000
                    elif self.mode=="delete_verify_lost":
                        self.expected_disconnect=True
                        return
            elif op == 0x1008:
                h=args[0]
                assert 0<h<0xffff0000 and h not in self.removed
                name = ("DSC%05d.JPG"%(h-JPEG+1) if self.demo and h>=JPEG else
                        {RAW:"DSC00001.NEF",JPEG:"DSC00002.JPG",NEW:"DSC00003.JPG",5:"DCIM",6:"DSC00004.MOV",
                         7:"DSC00005.BIN",8:"DSC00006.JPG",9:"DSC00007.HEIC",10:"DSC00008.nrw",
                         11:"DSC00009.JPEG",12:"DSC00010.NEV",13:"ALBUM.JPG"}[h])
                fmt={5:0x3001,7:0xB982,11:0x300A,13:0x3001}.get(h,0x3801)
                if self.mode=="invalid_string":
                    self.expected_disconnect=True
                card=CARD1 if (self.demo and h>=JPEG) or h in (RAW,NEW,5) else CARD2
                data = (pack("<IHHI",card,fmt,int(self.locked or h==8),len(self.photo))
                        + b"\0"*36 + pack("<I",self.version) + (text(name) if self.mode!="invalid_string" else b"\xff\x00")
                        + text("20261225T120012")+text("20261225T120012")+text(""))
            elif op == 0x100B:
                assert modern and not self.readonly_card and not self.locked and not self.live
                h,second=args
                assert 0<h<0xffff0000 and second==0 and h not in self.removed
                assert h in {RAW,JPEG,NEW,9,10} or (self.demo and JPEG<=h<JPEG+4+self.shots)
                self.deletes.append(h)
                if self.mode=="delete_busy":
                    code=0x2019
                elif self.mode=="delete_denied":
                    code=0x200F
                else:
                    pending_card=CARD1 if (self.demo and h>=JPEG) or h in (RAW,NEW) else CARD2
                    if self.mode!="delete_ignored": self.removed.add(h)
                    if self.mode=="delete_no_reply":
                        self.expected_disconnect=True
                        return
            elif op == 0x100A:
                assert self.demo or self.mode=="mixed" or args[0] in (RAW,JPEG,NEW)
                self.thumb_ids.append(args[0])
                code=0x2010 if modern and not self.demo else OK
                data=self.frame if code==OK else None
                if self.mode=="bytes":
                    code,data=OK,b"metadata"+self.frame+b"\x00"
            elif op == 0x90C4:
                if self.mode=="preview_nothumb":
                    code=0x2010
                else:
                    data=self.frame
            elif op == 0x101B:
                assert (self.demo or args[0]==RAW) and 0<args[2]<=1048576
                data=self.photo[args[1]:args[1]+args[2]]
                param=len(data)
                self.pieces+=1
                if self.mode in ("stall","truncated","bad_tx","oversize"):
                    self.expected_disconnect=True
                    declared=len(data) + (1 if self.mode=="oversize" else 0)
                    ident=tx+(1 if self.mode=="bad_tx" else 0)
                    cmd.sendall(packet(9,pack("<IQ",ident,declared)))
                    if self.mode=="stall":
                        cmd.sendall(packet(10,pack("<I",tx)+data[:32768]))
                        assert cmd.recv(1)==b""
                    elif self.mode=="truncated":
                        cmd.sendall(packet(12,pack("<I",tx)+data[:3]) + packet(7,pack("<HI",OK,tx)))
                    return
            elif op == 0x1009:
                assert args==(RAW,) and not modern
                data=PHOTO
            elif op == 0x1015 and args==(0xD1A4,):
                assert args==(0xD1A4,)
                data=pack("<I",0x100 if self.mode=="low_battery" else 0)
            elif op in (0x1014,0x1015,0x1016):
                (field,)=args
                kind,value,writable,options=self.fields[field]
                fmt=TYPES[kind]
                if op==0x1015:
                    if field==POWER and self.mode in ("keepalive_lost","size_disconnect"):
                        self.expected_disconnect=True
                        return
                    if field==PREVIEW_SIZE and self.size_busy>0:
                        self.size_busy-=1
                        code=0x2019
                    elif field==POWER and self.mode=="keepalive_closed":
                        self.expected_disconnect=True
                        code=0x2003
                    elif field==POWER and self.mode=="keepalive_busy":
                        code=0x2019
                    else:
                        data=pack("<"+fmt,value)
                elif op==0x1014:
                    data=pack("<HHB"+fmt*2,field,kind,int(writable),value,value)
                    if not options:
                        data+=b"\x00"
                    elif isinstance(options,tuple):
                        data+=b"\x01"+pack("<"+fmt*3,*options)
                    else:
                        data+=pack("<BH"+fmt*len(options),2,len(options),*options)
                    if self.mode=="bad_descriptor" and field==WB:
                        data=data[:-3]
                    if self.mode=="size_malformed" and field==PREVIEW_SIZE:
                        data=data[:-1]
                else:
                    assert writable and self.mode!="readonly"
                    if field==PREVIEW_SIZE:
                        assert not self.live and kind==2 and not isinstance(options,tuple)
                    ident,n=unpack("<IQ",parse(cmd,9))
                    assert ident==tx and n==len(pack("<"+fmt,value))
                    ident,new=unpack("<I"+fmt,parse(cmd,12))
                    assert ident==tx
                    if isinstance(options,tuple):
                        lo,hi,step=options
                        assert lo<=new<=hi and (new-lo)%step==0
                    else:
                        assert new in options
                    self.writes.append((field,new))
                    if self.mode=="size_lost":
                        self.expected_disconnect=True
                        return
                    if self.mode=="size_refused_after" and new==3:
                        code=0x201C
                    elif self.mode in ("write_refused","size_refused"):
                        code=0x201C
                    elif self.mode not in ("write_ignored","size_ignored"):
                        self.fields[field]=(kind,new,writable,options)
                        if self.mode=="size_busy_after": self.size_busy=2
            elif op == 0x9201:
                assert not self.live
                self.live=True
            elif op == 0x90C8:
                code=0x2019 if self.calls.count(op)==1 else OK
            elif op == 0x9428:
                if self.mode=="legacy_frame":
                    code=0x2005
                elif self.mode=="frame_busy" and self.calls.count(op)<=2:
                    code=0x2019
                elif self.mode=="frame_stuck":
                    code=0x2019
                elif self.mode=="frame_bad":
                    data=FRAME[:-2]
                elif self.mode=="frame_large":
                    cmd.sendall(packet(9,pack("<IQ",tx,16*1024*1024+1)))
                    self.expected_disconnect=True
                    return
                elif not self.live:
                    code=0xA00B
                else:
                    if self.demo: time.sleep(.08)
                    data=b"Zzz"*128+self.frame+b"\0"
            elif op == 0x9203:
                assert self.mode=="legacy_frame"
                data=b"meta"+FRAME
            elif op == 0x9202:
                assert self.live
                self.live=False
                if self.mode=="size_change_on_pause":
                    self.fields[PREVIEW_SIZE]=(2,3,True,[1,2,3])
            elif op in {0x9207,0x100E}:
                assert args==((0xfffffffe,0) if modern else (0,0))
                assert self.live==modern
                self.shots+=1
                if self.mode=="out_of_focus":
                    code=0xA002
                elif self.mode=="lost_reply":
                    self.expected_disconnect=True
                    return
                else:
                    if self.demo: self.fields[LEFT]=(6,max(0,31-self.shots),False,[])
                    if self.mode=="restart":
                        self.live=False
                    added=JPEG+3+self.shots if self.demo else NEW
                    evt.sendall(packet(8,pack("<HII",0x4002,tx,added)))
            elif op == 0x1003:
                assert not self.app_mode and not self.live
                self.closed=True
            else:
                raise AssertionError(hex(op))
            respond(cmd,tx,data,code,param)


def check(lib,root,mode):
    fake=Body(mode)
    ctx=lib.nk_create()
    assert ctx
    out=root/"image"
    path=os.fsencode(out)
    out.write_bytes(b"existing")
    def call(name,*args,fail=False):
        rc=getattr(lib,"nk_"+name)(ctx,*args)
        assert (rc!=0)==fail,(name,rc,lib.nk_error(ctx).decode())
        if fail:
            assert lib.nk_error(ctx)
        return lib.nk_result(ctx).decode()
    try:
        call("set_id",b"invalid",fail=True)
        call("set_id",GUID.encode())
        call("connect",b"203.0.113.5",fake.port,0,fail=True)
        model=call("connect",b"127.0.0.1",fake.port,0,fail=mode=="denied")
        if mode=="denied":
            assert "授权" in lib.nk_error(ctx).decode()
            return
        assert model.startswith("NIKON")
        if mode.startswith("keepalive_"):
            before=len(fake.calls)
            fail=mode in ("keepalive_closed","keepalive_lost")
            call("keepalive",fail=fail)
            assert fake.calls[before:]==[0x90C8 if mode=="keepalive_ready" else 0x1015]
            assert not fake.writes and not fake.shots and not fake.live
            return
        def size(wanted,expected):
            rc=lib.nk_preview_size(ctx,wanted)
            assert rc==expected,(mode,wanted,rc,expected,lib.nk_error(ctx).decode())
            if expected<0: assert lib.nk_error(ctx)
        if mode.startswith("size_"):
            first=fake.fields.get(PREVIEW_SIZE,(0,0))[1]
            size(-1,0)
            size(5,0)
            if mode in ("size_absent","size_wrong_type"):
                size(0,0); size(1,0); size(4,0)
                assert not fake.writes
                return
            size(0,first)
            if mode in ("size_readonly","size_range","size_malformed"):
                size(3,0)
                assert not fake.writes
                return
            if mode=="size_lost":
                size(1,-1)
                assert fake.writes==[(PREVIEW_SIZE,1)]
                return
            if mode=="size_subset":
                size(3,0)
                assert not fake.writes
                size(1,1); size(4,first)
                return
            if mode=="size_original_three":
                size(2,2); size(1,1); size(4,3); size(4,3)
                assert fake.writes==[(PREVIEW_SIZE,2),(PREVIEW_SIZE,1),(PREVIEW_SIZE,3)]
                return
            if mode=="size_standby_stop":
                size(3,3)
                call("live",0)
                assert fake.writes==[(PREVIEW_SIZE,3),(PREVIEW_SIZE,2)]
                return
            call("live",1)
            size(2,2)
            assert not fake.writes and fake.calls.count(0x9201)==1
            if mode in ("size_refused","size_ignored","size_change_on_pause"):
                size(1,0)
                assert fake.live and lib.nk_streaming(ctx)
                call("live",0)
                if mode=="size_change_on_pause":
                    assert not fake.writes and fake.fields[PREVIEW_SIZE][1]==3
                else:
                    assert fake.writes==[(PREVIEW_SIZE,1)] and fake.fields[PREVIEW_SIZE][1]==2
                return
            size(1,1)
            assert fake.live and lib.nk_streaming(ctx)
            assert fake.calls.count(0x9201)==2 and fake.calls.count(0x9202)==1
            if mode=="size_destroy": return
            if mode=="size_disconnect":
                call("keepalive",fail=True)
                size(4,-1)
                call("live",0,fail=True)
                return
            if mode=="size_refused_after":
                size(3,0); size(0,1)
                assert fake.live and lib.nk_streaming(ctx)
                call("live",0)
                assert fake.writes==[(PREVIEW_SIZE,1),(PREVIEW_SIZE,3),(PREVIEW_SIZE,2)]
                assert fake.fields[PREVIEW_SIZE][1]==2
                return
            if mode=="size_external":
                fake.fields[PREVIEW_SIZE]=(2,3,True,[1,2,3])
                size(4,0); size(1,0); size(0,3)
                call("live",0)
                assert fake.writes==[(PREVIEW_SIZE,1)] and fake.fields[PREVIEW_SIZE][1]==3
                return
            call("frame",path)
            call("keepalive")
            assert fake.live and out.read_bytes()==FRAME
            size(3,3)
            call("live",0)
            size(0,2)
            assert fake.writes==[(PREVIEW_SIZE,1),(PREVIEW_SIZE,3),(PREVIEW_SIZE,2)]
            return
        def binary(name,fail=False):
            p=ct.POINTER(ct.c_uint8)()
            length=ct.c_size_t(99)
            call(name,ct.byref(p),ct.byref(length),fail=fail)
            if fail or not p:
                assert not p and length.value==0
                return b""
            assert 0<length.value<=16*1024*1024
            return ct.string_at(p,length.value)
        if mode=="bytes":
            binary("frame_bytes",fail=True)
            length=ct.c_size_t(10)
            call("frame_bytes",None,ct.byref(length),fail=True)
            assert length.value==0
            call("latest_thumb",None,None,fail=True)
            call("live",1)
            start=len(fake.calls)
            for _ in range(12):
                assert binary("frame_bytes")==FRAME
            assert fake.calls[start:]==[0x9428]*12
            assert binary("latest_thumb")==FRAME
            assert fake.calls[start+12:]==[0x1007,0x1008,0x100A]
            assert fake.thumb_ids==[JPEG]
            call("capture")
            start=len(fake.calls)
            assert binary("latest_thumb")==FRAME
            assert fake.calls[start:]==[0x100A] and fake.thumb_ids==[JPEG,NEW]
            assert binary("frame_bytes")==FRAME and fake.shots==1
            assert out.read_bytes()==b"existing"
            call("live",0)
            return
        if mode.startswith("preview_"):
            call("live",1)
            start=len(fake.calls)
            result=binary("latest_thumb")
            reads=fake.calls[start:]
            if mode=="preview_many":
                assert result==FRAME and fake.thumb_ids==[JPEG]
                assert reads==[0x1007,0x1008,0x100A,0x90C4]
            else:
                assert not result
                if mode=="preview_sparse":
                    assert reads==[0x1007,0x1008,0x1008]
                elif mode=="preview_nothumb":
                    assert reads==[0x1007,0x1008,0x100A,0x90C4]
                else:
                    assert reads==[0x1007]
            if not result:
                assert not binary("latest_thumb") and fake.calls[start:]==reads
            assert binary("frame_bytes")==FRAME and not fake.writes and fake.shots==0
            call("live",0)
            return
        if mode.startswith("frame_"):
            call("live",1)
            started=time.monotonic()
            result=binary("frame_bytes",fail=mode!="frame_busy")
            if mode=="frame_busy":
                assert result==FRAME and fake.calls.count(0x9428)==3
            if mode=="frame_stuck":
                assert fake.calls.count(0x9428)==22 and time.monotonic()-started>=1.3
            if mode!="frame_large": call("live",0)
            return
        def controls(*args):
            result=json.loads(call("set_control" if args else "controls",*args))
            return result,{row["key"]:row for row in result["controls"]}
        if mode=="basic":
            call("keepalive")
            assert fake.calls[-1]==0x1001
            size(0,0); size(1,0)
            snapshot,rows=controls()
            assert not rows and snapshot["remaining"]==-1 and snapshot["battery"]==snapshot["mode"]==""
        if mode=="settings":
            call("live",1)
            snapshot,rows=controls()
            assert snapshot["mode"]=="M" and snapshot["battery"]=="85%" and snapshot["remaining"]==31
            assert not snapshot["focus"] and rows["tv"]["title"]=="1/125" and rows["av"]["title"]=="f/2.8"
            assert rows["iso"]["value"]=="250" and rows["wb"]["title"]=="自动"
            assert len(rows["ev"]["choices"])==13
            call("set_control",b"unknown",b"100",fail=True)
            call("set_control",b"tv",b"4294967295",fail=True)
            call("set_control",b"iso",b"320",fail=True)
            call("set_control",b"ev",b"150",fail=True)
            assert not fake.writes
            for key,field,val,label in [
                ("iso",ISO,400,"400"),("wb",WB,0x8010,"阴天"),("ev",EV,-500,"-0.5 EV"),
                ("av",AV,400,"f/4"),("tv",TV_EX,65536+500,"1/500")
            ]:
                snapshot,rows=controls(key.encode(),str(val).encode())
                assert rows[key]["value"]==str(val) and rows[key]["title"]==label
                assert fake.writes[-1]==(field,val)
            assert len(fake.writes)==5
            # Same value and stale controls after a physical mode change are never written.
            controls(b"iso",b"400")
            fake.fields[MODE]=(4,3,False,[])
            call("set_control",b"tv",b"65661",fail=True)
            snapshot,rows=controls()
            assert snapshot["mode"]=="A" and not rows["tv"]["choices"] and rows["av"]["choices"]
            fake.fields[MODE]=(4,4,False,[])
            snapshot,rows=controls()
            assert snapshot["mode"]=="S" and rows["tv"]["choices"] and not rows["av"]["choices"]
            fake.fields[MODE]=(4,2,False,[])
            snapshot,rows=controls()
            assert snapshot["mode"]=="P" and not rows["tv"]["choices"] and not rows["av"]["choices"]
            assert len(fake.writes)==5
            call("frame",path)
            call("live",0)
            return
        if mode=="readonly":
            size(0,2); size(1,0)
            assert all(not c["choices"] for c in controls()[1].values())
            call("set_control",b"iso",b"100",fail=True)
            assert not fake.writes
            return
        if mode in ("write_refused","write_ignored"):
            call("set_control",b"iso",b"400",fail=True)
            assert fake.writes==[(ISO,400)] and controls()[1]["iso"]["value"]=="250"
            return
        if mode=="bad_descriptor":
            _,rows=controls()
            for key in ("iso","ev","wb"):
                assert not rows[key]["choices"]
                call("set_control",key.encode(),b"100",fail=True)
            assert not fake.writes and rows["av"]["choices"]
            return
        if mode=="standard_tv":
            assert controls()[1]["tv"]["title"]=="1/125"
            assert controls(b"tv",b"40")[1]["tv"]["title"]=="1/250"
            assert controls(b"iso",b"128000")[1]["iso"]["value"]=="128000"
            assert fake.writes==[(TV,40),(ISO_EX,128000)]
            return
        if mode=="invalid_power":
            snapshot,rows=controls()
            assert snapshot["battery"]=="" and snapshot["remaining"]==-1
            return
        if mode=="invalid_string":
            call("list",0,1,fail=True)
            return
        if mode=="stall":
            task=threading.Thread(target=lib.nk_download,args=(ctx,RAW,path))
            task.start()
            until=time.monotonic()+2
            while not lib.nk_received(ctx) and time.monotonic()<until:
                time.sleep(0.01)
            assert lib.nk_received(ctx)==32768
            lib.nk_cancel(ctx)
            task.join(0.6)
            assert not task.is_alive() and lib.nk_error(ctx)
            assert out.read_bytes()==b"existing"
            return
        if mode in {"truncated","bad_tx","oversize"}:
            call("download",RAW,path,fail=True)
            assert out.read_bytes()==b"existing"
            return
        if mode=="low_battery":
            call("live",1,fail=True)
            assert "电量" in lib.nk_error(ctx).decode()
            return
        if mode=="mixed":
            def page(filter_name,offset=0,limit=1):
                return json.loads(call("list_filtered",offset,limit,filter_name.encode()))
            call("delete",JPEG,fail=True)
            call("list_filtered",0,2,b"unknown",fail=True)
            def ids(filter_name):
                offset=0
                collected=[]
                while offset>=0:
                    result=page(filter_name,offset)
                    assert len(result["items"])==1
                    row=result["items"][0]
                    assert row["kind"]==filter_name or filter_name=="all"
                    assert row["deletable"]==(row["id"] in {JPEG,RAW,10,9})
                    collected.append(row["id"])
                    assert result["next"]<0 or result["next"]>offset
                    offset=result["next"]
                return collected
            assert ids("all")==[JPEG,RAW,12,11,10,9,8,7,6]
            assert ids("raw")==[RAW,10]
            call("delete",RAW,fail=True)
            assert ids("jpg")==[JPEG,8]
            assert ids("video")==[12,11,7,6]
            for h in (6,7,11,12):
                call("download",h,path,fail=True)
                call("thumb",h,path)
                assert out.read_bytes()==FRAME
            call("list_filtered",1,4,b"raw",fail=True)
            page("all",0,32)
            for h in (0,0xffffffff,0xffff0001,5,6,7,8,11,12,13,NEW):
                call("delete",h,fail=True)
            assert not fake.deletes
            call("delete",RAW)
            assert fake.confirmed_cards==[CARD1]
            call("delete",RAW,fail=True)
            assert fake.deletes==[RAW] and ids("raw")==[10] and ids("jpg")==[JPEG,8]
            return
        if mode.startswith("delete_") or mode in {"locked","card_readonly"}:
            rows=json.loads(call("list",0,3))["items"]
            assert rows[0]["deletable"]==(mode not in {"locked","card_readonly"})
            if mode=="delete_reused": fake.version+=1
            if mode=="delete_protected": fake.locked=True
            if mode=="delete_lock_card": fake.readonly_card=True
            if mode=="delete_verify_large":
                call("delete",JPEG)
                assert fake.deletes==[JPEG] and fake.confirmed_cards==[CARD2]
                return
            call("delete",JPEG,fail=True)
            if mode=="delete_no_reply": assert "回执" in lib.nk_error(ctx).decode()
            verified=mode.startswith("delete_verify_") or mode=="delete_ignored"
            if verified:
                assert "未确认" in lib.nk_error(ctx).decode() and fake.confirmed_cards==[CARD2]
            call("delete",JPEG,fail=True)
            sent=verified or mode in {"delete_busy","delete_denied","delete_no_reply"}
            assert fake.deletes==([JPEG] if sent else [])
            return
        p=json.loads(call("list",0,1))
        assert p["items"]==[{"id":JPEG,"name":"DSC00002.JPG","size":len(PHOTO),"kind":"jpg","deletable":mode!="basic"}]
        if mode=="basic": call("delete",JPEG,fail=True)
        p=json.loads(call("list",p["next"],24))
        assert p=={"next":-1,"items":[
            {"id":RAW,"name":"DSC00001.NEF","size":len(PHOTO),"kind":"raw","deletable":mode!="basic"},
            {"id":6,"name":"DSC00004.MOV","size":len(PHOTO),"kind":"video","deletable":False}]}
        call("thumb",RAW,path)
        assert out.read_bytes()==FRAME
        call("download",RAW,path)
        assert out.read_bytes()==PHOTO
        assert lib.nk_received(ctx)==len(PHOTO)
        if mode=="basic":
            call("live",1,fail=True)
        else:
            assert fake.pieces==3
            call("live",1)
            call("frame",path)
            assert out.read_bytes()==FRAME and lib.nk_streaming(ctx)
            assert binary("frame_bytes")==FRAME
            if mode=="legacy_frame": assert fake.calls.count(0x9428)==1
        call("capture",fail=mode in ("out_of_focus","lost_reply"))
        assert fake.shots==1
        if mode=="lost_reply":
            assert "拍摄结果" in lib.nk_error(ctx).decode()
            return
        if mode!="basic":
            call("frame",path)
            if mode=="restart":
                assert fake.calls.count(0x9201)==2 and fake.shots==1
            call("live",0)
            assert not lib.nk_streaming(ctx)
        assert json.loads(call("list",0,1))["items"][0]["id"]==NEW
    finally:
        lib.nk_destroy(ctx)
        fake.join(3)
        if fake.fail:
            raise fake.fail
        if mode.startswith("size_"):
            assert not fake.shots and all(field==PREVIEW_SIZE for field,_ in fake.writes)
        if mode=="size_destroy":
            assert fake.closed and not fake.live and fake.writes==[(PREVIEW_SIZE,1),(PREVIEW_SIZE,2)]
        if mode=="size_disconnect":
            assert not fake.closed and fake.writes==[(PREVIEW_SIZE,1)]
        assert not fake.is_alive()
        assert list(root.glob("image.*"))==[]
        print(mode,"OK")


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("--serve",type=int,metavar="PORT",help="Run an interactive PTP/IP fixture on 127.0.0.1")
    parser.add_argument("--mixed",action="store_true",help="Add mock videos, RAW, HEIC and protected records")
    args=parser.parse_args()
    if args.serve is not None:
        sample=(Path(__file__).resolve().parents[2]/"app/src/main/assets/demo.jpg").read_bytes()
        port=args.serve
        try:
            while True:
                body=Body("mixed" if args.mixed else "modern",port,sample)
                port=body.port
                print("Nikon PTP/IP fixture on 127.0.0.1:%d, Android emulator 10.0.2.2:%d"%(port,port),flush=True)
                body.join()
                if body.fail: print("Failed:",body.fail,flush=True)
                print("Commands:",len(body.calls),"shots:",body.shots,"deletes:",body.deletes,flush=True)
        except KeyboardInterrupt:
            return
    src=Path(__file__).resolve().parents[2]/"app/src/main/cpp/nikon_wifi.cpp"
    with tempfile.TemporaryDirectory() as work:
        root=Path(work)
        name=root/("nikon.dylib" if sys.platform=="darwin" else "nikon.so")
        subprocess.run([os.environ.get("CXX","c++"),"-std=c++17","-DICYAN_CAMERA_TEST=1","-Wall","-Wextra","-Werror","-pthread",
                        "-fPIC","-shared",str(src),"-o",str(name)],check=True)
        api=ct.CDLL(str(name))
        ptr=ct.c_void_p
        string=ct.c_char_p
        integer=ct.c_int
        ident=ct.c_uint32
        output=[ct.POINTER(ct.POINTER(ct.c_uint8)),ct.POINTER(ct.c_size_t)]
        for method,args in dict(create=[],set_id=[string],connect=[string,ct.c_uint16,ct.c_uint64],
                                list=[integer,integer],destroy=[],cancel=[],thumb=[ident,string],
                                list_filtered=[integer,integer,string],delete=[ident],
                                download=[ident,string],live=[integer],streaming=[],frame=[string],
                                frame_bytes=output,latest_thumb=output,
                                preview_size=[integer],keepalive=[],
                                capture=[],result=[],error=[],received=[],controls=[],set_control=[string,string]).items():
            func=getattr(api,"nk_"+method)
            func.argtypes=[] if method=="create" else [ptr]+args
            func.restype={"create":ptr,"result":string,"error":string,"destroy":None,
                          "cancel":None,"received":ct.c_int64}.get(method,integer)
        for mode in ["modern","basic","out_of_focus","legacy_frame","low_battery","denied","invalid_string",
                     "stall","truncated","bad_tx","oversize","restart","lost_reply","settings","readonly",
                     "write_refused","write_ignored","bad_descriptor","standard_tv","invalid_power",
                     "mixed","locked","card_readonly","delete_reused","delete_protected","delete_lock_card",
                     "delete_busy","delete_denied","delete_no_reply","delete_ignored","delete_verify_busy",
                     "delete_verify_short","delete_verify_lost","delete_verify_large","bytes",
                     "preview_empty","preview_busy","preview_slow","preview_sparse","preview_many",
                     "preview_nothumb","frame_busy","frame_stuck","frame_bad","frame_large",
                     "size_live","size_destroy","size_standby_stop","size_readonly","size_absent",
                     "size_range","size_malformed","size_wrong_type","size_subset","size_original_three",
                     "size_external","size_change_on_pause","size_refused","size_ignored","size_lost",
                     "size_refused_after","size_disconnect","size_busy_after",
                     "keepalive_ok","keepalive_ready","keepalive_busy","keepalive_lost","keepalive_closed"]:
            check(api,root,mode)


if __name__=="__main__":
    main()
