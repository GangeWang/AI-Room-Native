import ctypes as c,ctypes.wintypes as w,json
class CPU(c.Structure):
 _fields_=[('mask',c.c_size_t),('relation',w.DWORD),('bits',c.c_uint64*2)]
k=c.WinDLL("kernel32",use_last_error=True)
k.GetLogicalProcessorInformation.argtypes=[c.POINTER(CPU),c.POINTER(w.DWORD)]
k.GetLogicalProcessorInformation.restype=w.BOOL
n=w.DWORD(0)
assert c.sizeof(CPU)==32 and not k.GetLogicalProcessorInformation(None,c.byref(n)) and c.get_last_error()==122
data=(CPU*(n.value//c.sizeof(CPU)))()
if not k.GetLogicalProcessorInformation(data,c.byref(n)):raise c.WinError(c.get_last_error())
cores=[int(row.mask) for row in data if row.relation==0]
groups=[[i for i in range(64) if v&(1<<i)] for v in cores]
assert len(cores)==8 and all(len(g)==2 for g in groups) and sorted(x for group in groups for x in group)==list(range(16))
chosen=groups[:4]
mask=sum(1<<i for group in chosen for i in group)
assert len(chosen)==4 and mask.bit_count()==8 and mask==255
print(json.dumps(dict(physical_cores=len(cores),threads=sum(map(len,groups)),siblings=groups,selected=chosen,mask=mask)))
