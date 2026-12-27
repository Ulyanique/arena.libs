// Go smoke test: no modules, so it builds without touching the network.
package main

import (
	"fmt"
	"runtime"
	"sort"
)

func main() {
	nums := []int{5, 3, 8, 1}
	sort.Ints(nums)
	sum := 0
	for _, n := range nums {
		sum += n
	}
	fmt.Printf("Go works, %s/%s, sorted=%v sum=%d\n", runtime.GOOS, runtime.GOARCH, nums, sum)
}
