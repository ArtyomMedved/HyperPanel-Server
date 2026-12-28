package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"github.com/pion/ice/v4"
	"github.com/pion/webrtc/v4"
	"github.com/pion/webrtc/v4/pkg/media"
	"net"
	"os"
	"strings"
	"time"
)

// NVENC emits Annex B access unit delimiters. Keep SPS/PPS with the matching frame.
func accessUnit(data []byte, eof bool) (int, []byte, error) {
	for i := 5; i+3 < len(data); i++ {
		if data[i] == 0 && data[i+1] == 0 && data[i+2] == 1 && data[i+3]&31 == 9 {
			if data[i-1] == 0 {
				i--
			}
			return i, data[:i], nil
		}
	}
	if eof && len(data) > 0 {
		return len(data), data, nil
	}
	return 0, nil, nil
}
func must(e error) {
	if e != nil {
		panic(e)
	}
}
func main() {
	in := bufio.NewReader(os.Stdin)
	line, err := in.ReadBytes('\n')
	must(err)
	var offer webrtc.SessionDescription
	must(json.Unmarshal(line, &offer))
	if offer.Type != webrtc.SDPTypeOffer || (strings.Count(offer.SDP, "\nm=") != 1 && !(strings.Count(offer.SDP, "\nm=") == 2 && strings.Contains(offer.SDP, "\nm=application "))) || !strings.Contains(offer.SDP, "m=video ") {
		return
	}
	var lines []string
	for _, l := range strings.Split(offer.SDP, "\n") {
		if !strings.HasPrefix(l, "a=candidate:") && !strings.HasPrefix(l, "a=end-of-candidates") {
			lines = append(lines, l)
		}
	}
	offer.SDP = strings.Join(lines, "\n")
	var se webrtc.SettingEngine
	se.SetLite(true)
	se.SetICEMulticastDNSMode(ice.MulticastDNSModeDisabled)
	se.SetNetworkTypes([]webrtc.NetworkType{webrtc.NetworkTypeUDP4})
	se.SetInterfaceFilter(func(name string) bool { return strings.EqualFold(name, "Tailscale") })
	_, network, _ := net.ParseCIDR("100.64.0.0/10")
	se.SetIPFilter(network.Contains)
	must(se.SetEphemeralUDPPortRange(52100, 52115))
	m := &webrtc.MediaEngine{}
	cap := webrtc.RTPCodecCapability{MimeType: "video/H264", ClockRate: 90000, SDPFmtpLine: "level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f", RTCPFeedback: []webrtc.RTCPFeedback{{Type: "nack"}, {Type: "nack", Parameter: "pli"}}}
	must(m.RegisterCodec(webrtc.RTPCodecParameters{RTPCodecCapability: cap, PayloadType: 102}, webrtc.RTPCodecTypeVideo))
	pc, err := webrtc.NewAPI(webrtc.WithSettingEngine(se), webrtc.WithMediaEngine(m)).NewPeerConnection(webrtc.Configuration{})
	must(err)
	defer pc.Close()
	track, err := webrtc.NewTrackLocalStaticSample(cap, "video", "HyperPanel")
	must(err)
	sender, err := pc.AddTrack(track)
	must(err)
	go func() {
		for {
			if _, _, err := sender.ReadRTCP(); err != nil {
				return
			}
		}
	}()
	// Each peer has a private stdout pipe to its authenticated Node session.
	pc.OnDataChannel(func(dc *webrtc.DataChannel) {
		label := dc.Label()
		if label != "input" && label != "motion" {
			dc.Close()
			return
		}
		dc.OnMessage(func(msg webrtc.DataChannelMessage) {
			if !msg.IsString || len(msg.Data) > 1024 || !json.Valid(msg.Data) {
				return
			}
			line, err := json.Marshal(struct {
				Channel string
				Payload json.RawMessage
			}{label, msg.Data})
			if err == nil {
				fmt.Println(string(line))
			}
		})
	})
	pc.OnConnectionStateChange(func(s webrtc.PeerConnectionState) {
		if s == webrtc.PeerConnectionStateFailed {
			os.Exit(1)
		}
	})
	must(pc.SetRemoteDescription(offer))
	answer, err := pc.CreateAnswer(nil)
	must(err)
	ready := webrtc.GatheringCompletePromise(pc)
	must(pc.SetLocalDescription(answer))
	<-ready
	if !strings.Contains(pc.LocalDescription().SDP, "a=candidate:") {
		return
	}
	out, err := json.Marshal(pc.LocalDescription())
	must(err)
	fmt.Println(string(out))
	frames := bufio.NewScanner(in)
	frames.Split(accessUnit)
	frames.Buffer(make([]byte, 1024*256), 4000000)
	last := time.Now()
	for frames.Scan() {
		delta := time.Since(last)
		last = time.Now()
		if delta > time.Second/10 || delta < time.Millisecond*10 {
			delta = time.Second / 30
		}
		if !bytes.Contains(frames.Bytes(), []byte{0, 0, 1}) {
			return
		}
		must(track.WriteSample(media.Sample{Data: frames.Bytes(), Duration: delta}))
	}
}
