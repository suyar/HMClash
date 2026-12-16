package main

import "testing"

func TestPhysicalResolvers(t *testing.T) {
	for _, tc := range []struct{ name, input, want string }{
		{"empty", "", ""},
		{"dual", "192.0.2.5,2001:db8:0::5,::ffff:192.0.2.5,2001:db8::5", "192.0.2.5:53,[2001:db8::5]:53"},
		{"private", "10.0.0.1,fd00::53", "10.0.0.1:53,[fd00::53]:53"},
		{"tunnel", "198.18.0.1,198.18.0.2,fdfe:dcba:9876::1,fdfe:dcba:9876::2,::ffff:198.18.0.2", ""},
		{"invalid", "bad,::,0.0.0.0,::1,127.0.0.1,224.0.0.1,ff02::1,255.255.255.255,fe80::1%vpn", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := physicalResolvers(tc.input); got != tc.want {
				t.Fatalf("got %q, want %q", got, tc.want)
			}
		})
	}
}
