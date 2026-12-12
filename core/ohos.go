//go:build ohos

package core

const harmonyOS = true

func init() {
	systemTimeWritable = false
}
