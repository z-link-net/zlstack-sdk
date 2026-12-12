package sharedruntime

type Event struct {
	Type   int
	ConnID uint64
}

type ListenerDebug struct {
	ListenerID        uint64
	Worker            uint16
	Port              uint16
	Active            bool
	ZlinkBound        bool
	BackendQueueBound bool
	XskmapRegistered  bool
	IngressReady      bool
	LastError         int32
}

type AfXdpDebug struct {
	HasInfo         bool
	HasOpenXsk      bool
	BindAttempted   bool
	BindOK          bool
	MapRegistered   bool
	RxRingReady     bool
	TxRingReady     bool
	Ifindex         uint32
	QueueID         uint32
	RxEntries       uint32
	TxEntries       uint32
	WakeupCount     uint64
	UmemBytes       uint64
	PollFDCalls     uint64
	PollFDLastErrno uint32
	BindLastErrno   uint16
	BindLastFlags   uint16
	BindCalls       uint32
	FillLevel       uint64
	CompLevel       uint64
	RxSeenPackets   uint64
	RxDropped       uint64
	TxInvalid       uint64
}

type HelloReq struct{}
type HelloResp struct{ ClientID uint64 }

type RegisterListenerReq struct {
	ClientID uint64
	Port     uint16
	Tag      string
}

type RegisterListenerResp struct{ ListenerID uint64 }

type PollEventsReq struct {
	ClientID  uint64
	MaxEvents int
	TimeoutMs int
}

type PollEventsResp struct{ Events []Event }

type AcceptReq struct {
	ClientID   uint64
	ListenerID uint64
}

type AcceptResp struct{ ConnID uint64 }

type RecvReq struct {
	ClientID uint64
	ConnID   uint64
	MaxLen   int
}

type RecvResp struct{ Data []byte }

type SendReq struct {
	ClientID uint64
	ConnID   uint64
	Data     []byte
}

type SendResp struct{ Sent int }

type CloseReq struct {
	ClientID uint64
	ConnID   uint64
}

type CloseResp struct{}

type ListenerStateReq struct {
	ClientID   uint64
	ListenerID uint64
}

type ListenerStateResp struct {
	Ready    bool
	Listener ListenerDebug
	AfXdp    AfXdpDebug
}
