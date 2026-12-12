package sharedruntime

import (
	"net"
	"net/rpc"
	"time"
)

type Client struct {
	rpc      *rpc.Client
	clientID uint64
}

func Dial(sockPath string) (*Client, error) {
	conn, err := net.Dial("unix", sockPath)
	if err != nil {
		return nil, err
	}
	rpcClient := rpc.NewClient(conn)
	var hello HelloResp
	if err := rpcClient.Call("RuntimeService.Hello", &HelloReq{}, &hello); err != nil {
		_ = rpcClient.Close()
		return nil, err
	}
	return &Client{rpc: rpcClient, clientID: hello.ClientID}, nil
}

func (c *Client) Close() error {
	return c.rpc.Close()
}

func (c *Client) RegisterListener(port uint16, tag string) (uint64, error) {
	var resp RegisterListenerResp
	err := c.rpc.Call("RuntimeService.RegisterListener", &RegisterListenerReq{ClientID: c.clientID, Port: port, Tag: tag}, &resp)
	return resp.ListenerID, err
}

func (c *Client) PollEvents(maxEvents int, timeout time.Duration) ([]Event, error) {
	var resp PollEventsResp
	err := c.rpc.Call("RuntimeService.PollEvents", &PollEventsReq{ClientID: c.clientID, MaxEvents: maxEvents, TimeoutMs: int(timeout / time.Millisecond)}, &resp)
	return resp.Events, err
}

func (c *Client) Accept(listenerID uint64) (uint64, error) {
	var resp AcceptResp
	err := c.rpc.Call("RuntimeService.Accept", &AcceptReq{ClientID: c.clientID, ListenerID: listenerID}, &resp)
	return resp.ConnID, err
}

func (c *Client) Recv(connID uint64, maxLen int) ([]byte, error) {
	var resp RecvResp
	err := c.rpc.Call("RuntimeService.Recv", &RecvReq{ClientID: c.clientID, ConnID: connID, MaxLen: maxLen}, &resp)
	return resp.Data, err
}

func (c *Client) Send(connID uint64, data []byte) (int, error) {
	var resp SendResp
	err := c.rpc.Call("RuntimeService.Send", &SendReq{ClientID: c.clientID, ConnID: connID, Data: data}, &resp)
	return resp.Sent, err
}

func (c *Client) CloseConn(connID uint64) error {
	return c.rpc.Call("RuntimeService.CloseConn", &CloseReq{ClientID: c.clientID, ConnID: connID}, &CloseResp{})
}

func (c *Client) ListenerState(listenerID uint64) (*ListenerStateResp, error) {
	var resp ListenerStateResp
	err := c.rpc.Call("RuntimeService.ListenerState", &ListenerStateReq{ClientID: c.clientID, ListenerID: listenerID}, &resp)
	return &resp, err
}
