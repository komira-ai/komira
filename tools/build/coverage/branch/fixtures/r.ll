; *** IR Dump After PGOInstrumentationUse on [module] ***

define internal void @"pkg::r::field_write()"(ptr noalias noundef nonnull %0, ptr noundef nonnull readonly %1, i64 noundef %2) #0 !dbg !46778 !prof !54489 {
  %4 = alloca ptr, i64 1, align 8, !dbg !46783
  %5 = alloca ptr, i64 1, align 8, !dbg !46783
  %6 = alloca ptr, i64 1, align 8, !dbg !46783
  %7 = alloca { { ptr, i64, i64 }, { i64 }, i64 }, i64 1, align 8, !dbg !46783
  call void @llvm.lifetime.end.p0(ptr %7), !dbg !46784
  call void @llvm.lifetime.start.p0(ptr %7), !dbg !46785
  call void @"pkg::r::entry_at()"(ptr %1, i64 %2, ptr %7), !dbg !46785
  %8 = getelementptr { i64 }, ptr %0, i32 0, i32 0, !dbg !46786
  %9 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %7, i32 0, i32 2, !dbg !46781
  %10 = load i64, ptr %9, align 8, !dbg !46781
  %11 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %7, i32 0, i32 0, i32 2, !dbg !46781
  %12 = load i64, ptr %11, align 8, !dbg !46781
  %13 = and i64 %12, 4611686018427387904, !dbg !46781
  %14 = icmp ne i64 %13, 0, !dbg !46781
  br i1 %14, label %15, label %48, !dbg !46781, !prof !54493

15:                                               ; preds = %3
  %16 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %7, i32 0, i32 0, i32 0, !dbg !46781
  %17 = load ptr, ptr %16, align 8, !dbg !46781
  call void asm sideeffect "nop", ""(), !dbg !46781
  %18 = getelementptr inbounds i8, ptr %17, i32 -8, !dbg !46781
  call void asm sideeffect "nop", ""(), !dbg !46781
  call void @llvm.lifetime.end.p0(ptr %6), !dbg !46787
  store ptr %18, ptr %6, align 8, !dbg !46788
  call void @llvm.lifetime.end.p0(ptr %6), !dbg !46787
  call void asm sideeffect "nop", ""(), !dbg !46781
  call void asm sideeffect "nop", ""(), !dbg !46789
  call void asm sideeffect "nop", ""(), !dbg !46782
  call void @llvm.lifetime.end.p0(ptr %5), !dbg !46790
  store ptr %18, ptr %5, align 8, !dbg !46791
  call void @llvm.lifetime.end.p0(ptr %5), !dbg !46790
  call void asm sideeffect "nop", ""(), !dbg !46781
  %19 = getelementptr { i64 }, ptr %18, i32 0, i32 0, !dbg !46792
  call void @llvm.lifetime.end.p0(ptr %4), !dbg !46793
  store ptr %19, ptr %4, align 8, !dbg !46793
  call void @llvm.lifetime.end.p0(ptr %4), !dbg !46793
  call void asm sideeffect "nop", ""(), !dbg !46794
  %20 = atomicrmw sub ptr %19, i64 1 release, align 8, !dbg !46795
  %21 = icmp eq i64 %20, 1, !dbg !46781
  br i1 %21, label %22, label %46, !dbg !46781, !prof !54493

22:                                               ; preds = %15
  fence acquire, !dbg !46781
  %23 = call { ptr } @"std::memory::alloc::ThinAllocation::__init__()"(ptr %18), !dbg !46781
  %24 = load i64, ptr %11, align 8, !dbg !46781
  %25 = and i64 %24, -9223372036854775808, !dbg !46781
  %26 = icmp ne i64 %25, 0, !dbg !46781
  br i1 %26, label %27, label %28, !dbg !46781, !prof !54490

27:                                               ; preds = %22
  br label %41, !dbg !46781

28:                                               ; preds = %22
  %29 = load i64, ptr %11, align 8, !dbg !46781
  %30 = and i64 %29, 4611686018427387904, !dbg !46781
  %31 = icmp ne i64 %30, 0, !dbg !46781
  %32 = xor i1 %31, true, !dbg !46781
  br i1 %32, label %33, label %36, !dbg !46781, !prof !54490

33:                                               ; preds = %28
  %34 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %7, i32 0, i32 0, i32 1, !dbg !46781
  %35 = load i64, ptr %34, align 8, !dbg !46781
  br label %39, !dbg !46781

36:                                               ; preds = %28
  %37 = load i64, ptr %11, align 8, !dbg !46781
  %38 = shl i64 %37, 3, !dbg !46781
  br label %39, !dbg !46781

39:                                               ; preds = %33, %36
  %40 = phi i64 [ %38, %36 ], [ %35, %33 ], !dbg !46781
  br label %41, !dbg !46781

41:                                               ; preds = %27, %39
  %42 = phi i64 [ %40, %39 ], [ 23, %27 ], !dbg !46781
  %43 = add i64 %42, 8, !dbg !46781
  call void asm sideeffect "nop", ""(), !dbg !46781
  %44 = insertvalue { i64 } undef, i64 %43, 0, !dbg !46796
  %45 = call { { ptr }, { i64 } } @"std::memory::alloc::ThinAllocation::unsafe_with_layout()"({ ptr } %23, { i64 } %44), !dbg !46781
  call void @"std::memory::alloc::dealloc()"({ { ptr }, { i64 } } %45), !dbg !46781
  br label %47, !dbg !46781

46:                                               ; preds = %15
  br label %47, !dbg !46781

47:                                               ; preds = %41, %46
  br label %49, !dbg !46781

48:                                               ; preds = %3
  br label %49, !dbg !46781

49:                                               ; preds = %47, %48
  call void @llvm.lifetime.end.p0(ptr %7), !dbg !46781
  store i64 %10, ptr %8, align 8, !dbg !46781
  ret void, !dbg !46797
}

define internal i64 @"pkg::r::kind_of()"(ptr noundef nonnull readonly %0, i64 noundef %1) #0 !dbg !46733 !prof !54497 {
  %3 = alloca ptr, i64 1, align 8, !dbg !46740
  %4 = alloca ptr, i64 1, align 8, !dbg !46740
  %5 = alloca ptr, i64 1, align 8, !dbg !46740
  %6 = alloca { i64 }, i64 1, align 8, !dbg !46740
  %7 = alloca ptr, i64 1, align 8, !dbg !46740
  %8 = alloca ptr, i64 1, align 8, !dbg !46740
  %9 = alloca ptr, i64 1, align 8, !dbg !46740
  %10 = alloca { i64 }, i64 1, align 8, !dbg !46740
  %11 = alloca ptr, i64 1, align 8, !dbg !46740
  %12 = alloca ptr, i64 1, align 8, !dbg !46740
  %13 = alloca ptr, i64 1, align 8, !dbg !46740
  %14 = alloca { i64 }, i64 1, align 8, !dbg !46740
  %15 = alloca { { ptr, i64, i64 }, { i64 }, i64 }, i64 1, align 8, !dbg !46740
  call void @llvm.lifetime.end.p0(ptr %15), !dbg !46741
  call void @llvm.lifetime.start.p0(ptr %15), !dbg !46742
  call void @"pkg::r::entry_at()"(ptr %0, i64 %1, ptr %15), !dbg !46742
  %16 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %15, i32 0, i32 1, !dbg !46743
  call void @llvm.lifetime.end.p0(ptr %14), !dbg !46744
  call void @llvm.lifetime.start.p0(ptr %14), !dbg !46744
  store { i64 } zeroinitializer, ptr %14, align 8, !dbg !46744
  %17 = call i1 @"pkg::r::Kind::__eq__()"(ptr %16, ptr %14), !dbg !46745
  call void @llvm.lifetime.end.p0(ptr %14), !dbg !46745
  br i1 %17, label %18, label %60, !dbg !46736, !prof !54574

18:                                               ; preds = %2
  %19 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %15, i32 0, i32 0, i32 2, !dbg !46736
  %20 = load i64, ptr %19, align 8, !dbg !46736
  %21 = and i64 %20, 4611686018427387904, !dbg !46736
  %22 = icmp ne i64 %21, 0, !dbg !46736
  br i1 %22, label %23, label %56, !dbg !46736, !prof !54493

23:                                               ; preds = %18
  %24 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %15, i32 0, i32 0, i32 0, !dbg !46736
  %25 = load ptr, ptr %24, align 8, !dbg !46736
  call void asm sideeffect "nop", ""(), !dbg !46736
  %26 = getelementptr inbounds i8, ptr %25, i32 -8, !dbg !46736
  call void asm sideeffect "nop", ""(), !dbg !46736
  call void @llvm.lifetime.end.p0(ptr %13), !dbg !46746
  store ptr %26, ptr %13, align 8, !dbg !46747
  call void @llvm.lifetime.end.p0(ptr %13), !dbg !46746
  call void asm sideeffect "nop", ""(), !dbg !46736
  call void asm sideeffect "nop", ""(), !dbg !46748
  call void asm sideeffect "nop", ""(), !dbg !46737
  call void @llvm.lifetime.end.p0(ptr %12), !dbg !46749
  store ptr %26, ptr %12, align 8, !dbg !46750
  call void @llvm.lifetime.end.p0(ptr %12), !dbg !46749
  call void asm sideeffect "nop", ""(), !dbg !46736
  %27 = getelementptr { i64 }, ptr %26, i32 0, i32 0, !dbg !46751
  call void @llvm.lifetime.end.p0(ptr %11), !dbg !46752
  store ptr %27, ptr %11, align 8, !dbg !46752
  call void @llvm.lifetime.end.p0(ptr %11), !dbg !46752
  call void asm sideeffect "nop", ""(), !dbg !46753
  %28 = atomicrmw sub ptr %27, i64 1 release, align 8, !dbg !46754
  %29 = icmp eq i64 %28, 1, !dbg !46736
  br i1 %29, label %30, label %54, !dbg !46736, !prof !54493

30:                                               ; preds = %23
  fence acquire, !dbg !46736
  %31 = call { ptr } @"std::memory::alloc::ThinAllocation::__init__()"(ptr %26), !dbg !46736
  %32 = load i64, ptr %19, align 8, !dbg !46736
  %33 = and i64 %32, -9223372036854775808, !dbg !46736
  %34 = icmp ne i64 %33, 0, !dbg !46736
  br i1 %34, label %35, label %36, !dbg !46736, !prof !54490

35:                                               ; preds = %30
  br label %49, !dbg !46736

36:                                               ; preds = %30
  %37 = load i64, ptr %19, align 8, !dbg !46736
  %38 = and i64 %37, 4611686018427387904, !dbg !46736
  %39 = icmp ne i64 %38, 0, !dbg !46736
  %40 = xor i1 %39, true, !dbg !46736
  br i1 %40, label %41, label %44, !dbg !46736, !prof !54490

41:                                               ; preds = %36
  %42 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %15, i32 0, i32 0, i32 1, !dbg !46736
  %43 = load i64, ptr %42, align 8, !dbg !46736
  br label %47, !dbg !46736

44:                                               ; preds = %36
  %45 = load i64, ptr %19, align 8, !dbg !46736
  %46 = shl i64 %45, 3, !dbg !46736
  br label %47, !dbg !46736

47:                                               ; preds = %41, %44
  %48 = phi i64 [ %46, %44 ], [ %43, %41 ], !dbg !46736
  br label %49, !dbg !46736

49:                                               ; preds = %35, %47
  %50 = phi i64 [ %48, %47 ], [ 23, %35 ], !dbg !46736
  %51 = add i64 %50, 8, !dbg !46736
  call void asm sideeffect "nop", ""(), !dbg !46736
  %52 = insertvalue { i64 } undef, i64 %51, 0, !dbg !46755
  %53 = call { { ptr }, { i64 } } @"std::memory::alloc::ThinAllocation::unsafe_with_layout()"({ ptr } %31, { i64 } %52), !dbg !46736
  call void @"std::memory::alloc::dealloc()"({ { ptr }, { i64 } } %53), !dbg !46736
  br label %55, !dbg !46736

54:                                               ; preds = %23
  br label %55, !dbg !46736

55:                                               ; preds = %49, %54
  br label %57, !dbg !46736

56:                                               ; preds = %18
  br label %57, !dbg !46736

57:                                               ; preds = %55, %56
  call void @llvm.lifetime.end.p0(ptr %15), !dbg !46736
  br label %147, !dbg !46736

58:                                               ; preds = %144
  %59 = phi i64 [ %104, %144 ], !dbg !46736
  br label %147, !dbg !46736

60:                                               ; preds = %2
  call void @llvm.lifetime.end.p0(ptr %10), !dbg !46756
  call void @llvm.lifetime.start.p0(ptr %10), !dbg !46756
  store { i64 } { i64 1 }, ptr %10, align 8, !dbg !46756
  %61 = call i1 @"pkg::r::Kind::__eq__()"(ptr %16, ptr %10), !dbg !46757
  call void @llvm.lifetime.end.p0(ptr %10), !dbg !46757
  br i1 %61, label %62, label %103, !dbg !46758, !prof !54569

62:                                               ; preds = %60
  %63 = phi i64 [ 0, %60 ], !dbg !46736
  %64 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %15, i32 0, i32 0, i32 2, !dbg !46736
  %65 = load i64, ptr %64, align 8, !dbg !46736
  %66 = and i64 %65, 4611686018427387904, !dbg !46736
  %67 = icmp ne i64 %66, 0, !dbg !46736
  br i1 %67, label %68, label %101, !dbg !46736, !prof !54493

68:                                               ; preds = %62
  %69 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %15, i32 0, i32 0, i32 0, !dbg !46736
  %70 = load ptr, ptr %69, align 8, !dbg !46736
  call void asm sideeffect "nop", ""(), !dbg !46736
  %71 = getelementptr inbounds i8, ptr %70, i32 -8, !dbg !46736
  call void asm sideeffect "nop", ""(), !dbg !46736
  call void @llvm.lifetime.end.p0(ptr %9), !dbg !46746
  store ptr %71, ptr %9, align 8, !dbg !46747
  call void @llvm.lifetime.end.p0(ptr %9), !dbg !46746
  call void asm sideeffect "nop", ""(), !dbg !46736
  call void asm sideeffect "nop", ""(), !dbg !46748
  call void asm sideeffect "nop", ""(), !dbg !46737
  call void @llvm.lifetime.end.p0(ptr %8), !dbg !46749
  store ptr %71, ptr %8, align 8, !dbg !46750
  call void @llvm.lifetime.end.p0(ptr %8), !dbg !46749
  call void asm sideeffect "nop", ""(), !dbg !46736
  %72 = getelementptr { i64 }, ptr %71, i32 0, i32 0, !dbg !46751
  call void @llvm.lifetime.end.p0(ptr %7), !dbg !46752
  store ptr %72, ptr %7, align 8, !dbg !46752
  call void @llvm.lifetime.end.p0(ptr %7), !dbg !46752
  call void asm sideeffect "nop", ""(), !dbg !46753
  %73 = atomicrmw sub ptr %72, i64 1 release, align 8, !dbg !46754
  %74 = icmp eq i64 %73, 1, !dbg !46736
  br i1 %74, label %75, label %99, !dbg !46736, !prof !54493

75:                                               ; preds = %68
  fence acquire, !dbg !46736
  %76 = call { ptr } @"std::memory::alloc::ThinAllocation::__init__()"(ptr %71), !dbg !46736
  %77 = load i64, ptr %64, align 8, !dbg !46736
  %78 = and i64 %77, -9223372036854775808, !dbg !46736
  %79 = icmp ne i64 %78, 0, !dbg !46736
  br i1 %79, label %80, label %81, !dbg !46736, !prof !54490

80:                                               ; preds = %75
  br label %94, !dbg !46736

81:                                               ; preds = %75
  %82 = load i64, ptr %64, align 8, !dbg !46736
  %83 = and i64 %82, 4611686018427387904, !dbg !46736
  %84 = icmp ne i64 %83, 0, !dbg !46736
  %85 = xor i1 %84, true, !dbg !46736
  br i1 %85, label %86, label %89, !dbg !46736, !prof !54490

86:                                               ; preds = %81
  %87 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %15, i32 0, i32 0, i32 1, !dbg !46736
  %88 = load i64, ptr %87, align 8, !dbg !46736
  br label %92, !dbg !46736

89:                                               ; preds = %81
  %90 = load i64, ptr %64, align 8, !dbg !46736
  %91 = shl i64 %90, 3, !dbg !46736
  br label %92, !dbg !46736

92:                                               ; preds = %86, %89
  %93 = phi i64 [ %91, %89 ], [ %88, %86 ], !dbg !46736
  br label %94, !dbg !46736

94:                                               ; preds = %80, %92
  %95 = phi i64 [ %93, %92 ], [ 23, %80 ], !dbg !46736
  %96 = add i64 %95, 8, !dbg !46736
  call void asm sideeffect "nop", ""(), !dbg !46736
  %97 = insertvalue { i64 } undef, i64 %96, 0, !dbg !46755
  %98 = call { { ptr }, { i64 } } @"std::memory::alloc::ThinAllocation::unsafe_with_layout()"({ ptr } %76, { i64 } %97), !dbg !46736
  call void @"std::memory::alloc::dealloc()"({ { ptr }, { i64 } } %98), !dbg !46736
  br label %100, !dbg !46736

99:                                               ; preds = %68
  br label %100, !dbg !46736

100:                                              ; preds = %94, %99
  br label %102, !dbg !46736

101:                                              ; preds = %62
  br label %102, !dbg !46736

102:                                              ; preds = %100, %101
  call void @llvm.lifetime.end.p0(ptr %15), !dbg !46736
  br label %147, !dbg !46758

103:                                              ; preds = %60
  %104 = phi i64 [ 0, %60 ], !dbg !46736
  call void @llvm.lifetime.end.p0(ptr %6), !dbg !46759
  call void @llvm.lifetime.start.p0(ptr %6), !dbg !46759
  store { i64 } { i64 2 }, ptr %6, align 8, !dbg !46759
  %105 = call i1 @"pkg::r::Kind::__eq__()"(ptr %16, ptr %6), !dbg !46738
  call void @llvm.lifetime.end.p0(ptr %6), !dbg !46738
  %106 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %15, i32 0, i32 0, i32 2, !dbg !46738
  %107 = load i64, ptr %106, align 8, !dbg !46738
  %108 = and i64 %107, 4611686018427387904, !dbg !46738
  %109 = icmp ne i64 %108, 0, !dbg !46738
  br i1 %109, label %110, label %143, !dbg !46738, !prof !54491

110:                                              ; preds = %103
  %111 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %15, i32 0, i32 0, i32 0, !dbg !46738
  %112 = load ptr, ptr %111, align 8, !dbg !46738
  call void asm sideeffect "nop", ""(), !dbg !46738
  %113 = getelementptr inbounds i8, ptr %112, i32 -8, !dbg !46738
  call void asm sideeffect "nop", ""(), !dbg !46738
  call void @llvm.lifetime.end.p0(ptr %5), !dbg !46760
  store ptr %113, ptr %5, align 8, !dbg !46761
  call void @llvm.lifetime.end.p0(ptr %5), !dbg !46760
  call void asm sideeffect "nop", ""(), !dbg !46738
  call void asm sideeffect "nop", ""(), !dbg !46762
  call void asm sideeffect "nop", ""(), !dbg !46739
  call void @llvm.lifetime.end.p0(ptr %4), !dbg !46763
  store ptr %113, ptr %4, align 8, !dbg !46764
  call void @llvm.lifetime.end.p0(ptr %4), !dbg !46763
  call void asm sideeffect "nop", ""(), !dbg !46738
  %114 = getelementptr { i64 }, ptr %113, i32 0, i32 0, !dbg !46765
  call void @llvm.lifetime.end.p0(ptr %3), !dbg !46766
  store ptr %114, ptr %3, align 8, !dbg !46766
  call void @llvm.lifetime.end.p0(ptr %3), !dbg !46766
  call void asm sideeffect "nop", ""(), !dbg !46767
  %115 = atomicrmw sub ptr %114, i64 1 release, align 8, !dbg !46768
  %116 = icmp eq i64 %115, 1, !dbg !46738
  br i1 %116, label %117, label %141, !dbg !46738, !prof !54493

117:                                              ; preds = %110
  fence acquire, !dbg !46738
  %118 = call { ptr } @"std::memory::alloc::ThinAllocation::__init__()"(ptr %113), !dbg !46738
  %119 = load i64, ptr %106, align 8, !dbg !46738
  %120 = and i64 %119, -9223372036854775808, !dbg !46738
  %121 = icmp ne i64 %120, 0, !dbg !46738
  br i1 %121, label %122, label %123, !dbg !46738, !prof !54490

122:                                              ; preds = %117
  br label %136, !dbg !46738

123:                                              ; preds = %117
  %124 = load i64, ptr %106, align 8, !dbg !46738
  %125 = and i64 %124, 4611686018427387904, !dbg !46738
  %126 = icmp ne i64 %125, 0, !dbg !46738
  %127 = xor i1 %126, true, !dbg !46738
  br i1 %127, label %128, label %131, !dbg !46738, !prof !54490

128:                                              ; preds = %123
  %129 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %15, i32 0, i32 0, i32 1, !dbg !46738
  %130 = load i64, ptr %129, align 8, !dbg !46738
  br label %134, !dbg !46738

131:                                              ; preds = %123
  %132 = load i64, ptr %106, align 8, !dbg !46738
  %133 = shl i64 %132, 3, !dbg !46738
  br label %134, !dbg !46738

134:                                              ; preds = %128, %131
  %135 = phi i64 [ %133, %131 ], [ %130, %128 ], !dbg !46738
  br label %136, !dbg !46738

136:                                              ; preds = %122, %134
  %137 = phi i64 [ %135, %134 ], [ 23, %122 ], !dbg !46738
  %138 = add i64 %137, 8, !dbg !46738
  call void asm sideeffect "nop", ""(), !dbg !46738
  %139 = insertvalue { i64 } undef, i64 %138, 0, !dbg !46769
  %140 = call { { ptr }, { i64 } } @"std::memory::alloc::ThinAllocation::unsafe_with_layout()"({ ptr } %118, { i64 } %139), !dbg !46738
  call void @"std::memory::alloc::dealloc()"({ { ptr }, { i64 } } %140), !dbg !46738
  br label %142, !dbg !46738

141:                                              ; preds = %110
  br label %142, !dbg !46738

142:                                              ; preds = %136, %141
  br label %144, !dbg !46738

143:                                              ; preds = %103
  br label %144, !dbg !46738

144:                                              ; preds = %142, %143
  call void @llvm.lifetime.end.p0(ptr %15), !dbg !46738
  br i1 %105, label %145, label %58, !dbg !46770, !prof !54491

145:                                              ; preds = %144
  %146 = phi i64 [ %104, %144 ], !dbg !46736
  br label %147, !dbg !46770

147:                                              ; preds = %57, %102, %145, %58
  %148 = phi i64 [ 3, %145 ], [ 2, %102 ], [ 4, %58 ], [ 1, %57 ], !dbg !46736
  ret i64 %148, !dbg !46771
}

define internal i64 @"pkg::r::try_name()"(ptr noundef nonnull readonly %0, i64 noundef %1) #0 !dbg !46954 !prof !54492 {
  %3 = alloca ptr, i64 1, align 8, !dbg !46963
  %4 = alloca ptr, i64 1, align 8, !dbg !46963
  %5 = alloca ptr, i64 1, align 8, !dbg !46963
  %6 = alloca ptr, i64 1, align 8, !dbg !46963
  %7 = alloca ptr, i64 1, align 8, !dbg !46963
  %8 = alloca ptr, i64 1, align 8, !dbg !46963
  %9 = alloca ptr, i64 1, align 8, !dbg !46963
  %10 = alloca ptr, i64 1, align 8, !dbg !46963
  %11 = alloca ptr, i64 1, align 8, !dbg !46963
  %12 = alloca { ptr, i64, i64 }, i64 1, align 8, !dbg !46963
  %13 = alloca { { ptr, i64, i64 }, { i64 }, i64 }, i64 1, align 8, !dbg !46963
  %14 = alloca { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, i64 1, align 8, !dbg !46963
  call void @llvm.lifetime.end.p0(ptr %14), !dbg !46959
  call void @llvm.lifetime.end.p0(ptr %13), !dbg !46964
  call void @llvm.lifetime.start.p0(ptr %13), !dbg !46964
  call void @"pkg::r::entry_at()"(ptr %0, i64 %1, ptr %13), !dbg !46964
  call void @llvm.lifetime.end.p0(ptr %12), !dbg !46959
  call void @llvm.lifetime.start.p0(ptr %14), !dbg !46959
  call void @llvm.lifetime.start.p0(ptr %12), !dbg !46959
  %15 = call i1 @"pkg::r::name_of()"(ptr %13, ptr %14, ptr %12), !dbg !46959
  %16 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %13, i32 0, i32 0, i32 2, !dbg !46959
  %17 = load i64, ptr %16, align 8, !dbg !46959
  %18 = and i64 %17, 4611686018427387904, !dbg !46959
  %19 = icmp ne i64 %18, 0, !dbg !46959
  br i1 %19, label %20, label %53, !dbg !46959, !prof !54491

20:                                               ; preds = %2
  %21 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %13, i32 0, i32 0, i32 0, !dbg !46959
  %22 = load ptr, ptr %21, align 8, !dbg !46959
  call void asm sideeffect "nop", ""(), !dbg !46959
  %23 = getelementptr inbounds i8, ptr %22, i32 -8, !dbg !46959
  call void asm sideeffect "nop", ""(), !dbg !46959
  call void @llvm.lifetime.end.p0(ptr %11), !dbg !46965
  store ptr %23, ptr %11, align 8, !dbg !46966
  call void @llvm.lifetime.end.p0(ptr %11), !dbg !46965
  call void asm sideeffect "nop", ""(), !dbg !46959
  call void asm sideeffect "nop", ""(), !dbg !46967
  call void asm sideeffect "nop", ""(), !dbg !46960
  call void @llvm.lifetime.end.p0(ptr %10), !dbg !46968
  store ptr %23, ptr %10, align 8, !dbg !46969
  call void @llvm.lifetime.end.p0(ptr %10), !dbg !46968
  call void asm sideeffect "nop", ""(), !dbg !46959
  %24 = getelementptr { i64 }, ptr %23, i32 0, i32 0, !dbg !46970
  call void @llvm.lifetime.end.p0(ptr %9), !dbg !46971
  store ptr %24, ptr %9, align 8, !dbg !46971
  call void @llvm.lifetime.end.p0(ptr %9), !dbg !46971
  call void asm sideeffect "nop", ""(), !dbg !46972
  %25 = atomicrmw sub ptr %24, i64 1 release, align 8, !dbg !46973
  %26 = icmp eq i64 %25, 1, !dbg !46959
  br i1 %26, label %27, label %51, !dbg !46959, !prof !54493

27:                                               ; preds = %20
  fence acquire, !dbg !46959
  %28 = call { ptr } @"std::memory::alloc::ThinAllocation::__init__()"(ptr %23), !dbg !46959
  %29 = load i64, ptr %16, align 8, !dbg !46959
  %30 = and i64 %29, -9223372036854775808, !dbg !46959
  %31 = icmp ne i64 %30, 0, !dbg !46959
  br i1 %31, label %32, label %33, !dbg !46959, !prof !54490

32:                                               ; preds = %27
  br label %46, !dbg !46959

33:                                               ; preds = %27
  %34 = load i64, ptr %16, align 8, !dbg !46959
  %35 = and i64 %34, 4611686018427387904, !dbg !46959
  %36 = icmp ne i64 %35, 0, !dbg !46959
  %37 = xor i1 %36, true, !dbg !46959
  br i1 %37, label %38, label %41, !dbg !46959, !prof !54490

38:                                               ; preds = %33
  %39 = getelementptr { { ptr, i64, i64 }, { i64 }, i64 }, ptr %13, i32 0, i32 0, i32 1, !dbg !46959
  %40 = load i64, ptr %39, align 8, !dbg !46959
  br label %44, !dbg !46959

41:                                               ; preds = %33
  %42 = load i64, ptr %16, align 8, !dbg !46959
  %43 = shl i64 %42, 3, !dbg !46959
  br label %44, !dbg !46959

44:                                               ; preds = %38, %41
  %45 = phi i64 [ %43, %41 ], [ %40, %38 ], !dbg !46959
  br label %46, !dbg !46959

46:                                               ; preds = %32, %44
  %47 = phi i64 [ %45, %44 ], [ 23, %32 ], !dbg !46959
  %48 = add i64 %47, 8, !dbg !46959
  call void asm sideeffect "nop", ""(), !dbg !46959
  %49 = insertvalue { i64 } undef, i64 %48, 0, !dbg !46974
  %50 = call { { ptr }, { i64 } } @"std::memory::alloc::ThinAllocation::unsafe_with_layout()"({ ptr } %28, { i64 } %49), !dbg !46959
  call void @"std::memory::alloc::dealloc()"({ { ptr }, { i64 } } %50), !dbg !46959
  br label %52, !dbg !46959

51:                                               ; preds = %20
  br label %52, !dbg !46959

52:                                               ; preds = %46, %51
  br label %54, !dbg !46959

53:                                               ; preds = %2
  br label %54, !dbg !46959

54:                                               ; preds = %52, %53
  call void @llvm.lifetime.end.p0(ptr %13), !dbg !46959
  br i1 %15, label %55, label %96, !dbg !46959, !prof !54491

55:                                               ; preds = %54
  %56 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %14, i32 0, i32 0, i32 2, !dbg !46959
  %57 = load i64, ptr %56, align 8, !dbg !46959
  %58 = and i64 %57, 4611686018427387904, !dbg !46959
  %59 = icmp ne i64 %58, 0, !dbg !46959
  br i1 %59, label %60, label %93, !dbg !46959, !prof !54493

60:                                               ; preds = %55
  %61 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %14, i32 0, i32 0, i32 0, !dbg !46959
  %62 = load ptr, ptr %61, align 8, !dbg !46959
  call void asm sideeffect "nop", ""(), !dbg !46959
  %63 = getelementptr inbounds i8, ptr %62, i32 -8, !dbg !46959
  call void asm sideeffect "nop", ""(), !dbg !46959
  call void @llvm.lifetime.end.p0(ptr %8), !dbg !46965
  store ptr %63, ptr %8, align 8, !dbg !46966
  call void @llvm.lifetime.end.p0(ptr %8), !dbg !46965
  call void asm sideeffect "nop", ""(), !dbg !46959
  call void asm sideeffect "nop", ""(), !dbg !46967
  call void asm sideeffect "nop", ""(), !dbg !46960
  call void @llvm.lifetime.end.p0(ptr %7), !dbg !46968
  store ptr %63, ptr %7, align 8, !dbg !46969
  call void @llvm.lifetime.end.p0(ptr %7), !dbg !46968
  call void asm sideeffect "nop", ""(), !dbg !46959
  %64 = getelementptr { i64 }, ptr %63, i32 0, i32 0, !dbg !46970
  call void @llvm.lifetime.end.p0(ptr %6), !dbg !46971
  store ptr %64, ptr %6, align 8, !dbg !46971
  call void @llvm.lifetime.end.p0(ptr %6), !dbg !46971
  call void asm sideeffect "nop", ""(), !dbg !46972
  %65 = atomicrmw sub ptr %64, i64 1 release, align 8, !dbg !46973
  %66 = icmp eq i64 %65, 1, !dbg !46959
  br i1 %66, label %67, label %91, !dbg !46959, !prof !54493

67:                                               ; preds = %60
  fence acquire, !dbg !46959
  %68 = call { ptr } @"std::memory::alloc::ThinAllocation::__init__()"(ptr %63), !dbg !46959
  %69 = load i64, ptr %56, align 8, !dbg !46959
  %70 = and i64 %69, -9223372036854775808, !dbg !46959
  %71 = icmp ne i64 %70, 0, !dbg !46959
  br i1 %71, label %72, label %73, !dbg !46959, !prof !54490

72:                                               ; preds = %67
  br label %86, !dbg !46959

73:                                               ; preds = %67
  %74 = load i64, ptr %56, align 8, !dbg !46959
  %75 = and i64 %74, 4611686018427387904, !dbg !46959
  %76 = icmp ne i64 %75, 0, !dbg !46959
  %77 = xor i1 %76, true, !dbg !46959
  br i1 %77, label %78, label %81, !dbg !46959, !prof !54490

78:                                               ; preds = %73
  %79 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %14, i32 0, i32 0, i32 1, !dbg !46959
  %80 = load i64, ptr %79, align 8, !dbg !46959
  br label %84, !dbg !46959

81:                                               ; preds = %73
  %82 = load i64, ptr %56, align 8, !dbg !46959
  %83 = shl i64 %82, 3, !dbg !46959
  br label %84, !dbg !46959

84:                                               ; preds = %78, %81
  %85 = phi i64 [ %83, %81 ], [ %80, %78 ], !dbg !46959
  br label %86, !dbg !46959

86:                                               ; preds = %72, %84
  %87 = phi i64 [ %85, %84 ], [ 23, %72 ], !dbg !46959
  %88 = add i64 %87, 8, !dbg !46959
  call void asm sideeffect "nop", ""(), !dbg !46959
  %89 = insertvalue { i64 } undef, i64 %88, 0, !dbg !46974
  %90 = call { { ptr }, { i64 } } @"std::memory::alloc::ThinAllocation::unsafe_with_layout()"({ ptr } %68, { i64 } %89), !dbg !46959
  call void @"std::memory::alloc::dealloc()"({ { ptr }, { i64 } } %90), !dbg !46959
  br label %92, !dbg !46959

91:                                               ; preds = %60
  br label %92, !dbg !46959

92:                                               ; preds = %86, %91
  br label %94, !dbg !46959

93:                                               ; preds = %55
  br label %94, !dbg !46959

94:                                               ; preds = %92, %93
  %95 = getelementptr { { ptr, i64, i64 }, { { { { { ptr }, i8 } } } } }, ptr %14, i32 0, i32 1, i32 0, !dbg !46959
  call void @"std::utils::variant::Variant::__deinit__()"(ptr %95), !dbg !46959
  call void @llvm.lifetime.end.p0(ptr %14), !dbg !46959
  call void @llvm.lifetime.end.p0(ptr %12), !dbg !46959
  br label %137, !dbg !46975

96:                                               ; preds = %54
  call void @llvm.lifetime.end.p0(ptr %14), !dbg !46959
  %97 = call i64 @"std::collections::string::string::String::byte_length()"(ptr %12), !dbg !46961
  %98 = getelementptr { ptr, i64, i64 }, ptr %12, i32 0, i32 2, !dbg !46961
  %99 = load i64, ptr %98, align 8, !dbg !46961
  %100 = and i64 %99, 4611686018427387904, !dbg !46961
  %101 = icmp ne i64 %100, 0, !dbg !46961
  br i1 %101, label %102, label %135, !dbg !46961, !prof !54490

102:                                              ; preds = %96
  %103 = getelementptr { ptr, i64, i64 }, ptr %12, i32 0, i32 0, !dbg !46961
  %104 = load ptr, ptr %103, align 8, !dbg !46961
  call void asm sideeffect "nop", ""(), !dbg !46961
  %105 = getelementptr inbounds i8, ptr %104, i32 -8, !dbg !46961
  call void asm sideeffect "nop", ""(), !dbg !46961
  call void @llvm.lifetime.end.p0(ptr %5), !dbg !46976
  store ptr %105, ptr %5, align 8, !dbg !46977
  call void @llvm.lifetime.end.p0(ptr %5), !dbg !46976
  call void asm sideeffect "nop", ""(), !dbg !46961
  call void asm sideeffect "nop", ""(), !dbg !46978
  call void asm sideeffect "nop", ""(), !dbg !46962
  call void @llvm.lifetime.end.p0(ptr %4), !dbg !46979
  store ptr %105, ptr %4, align 8, !dbg !46980
  call void @llvm.lifetime.end.p0(ptr %4), !dbg !46979
  call void asm sideeffect "nop", ""(), !dbg !46961
  %106 = getelementptr { i64 }, ptr %105, i32 0, i32 0, !dbg !46981
  call void @llvm.lifetime.end.p0(ptr %3), !dbg !46982
  store ptr %106, ptr %3, align 8, !dbg !46982
  call void @llvm.lifetime.end.p0(ptr %3), !dbg !46982
  call void asm sideeffect "nop", ""(), !dbg !46983
  %107 = atomicrmw sub ptr %106, i64 1 release, align 8, !dbg !46984
  %108 = icmp eq i64 %107, 1, !dbg !46961
  br i1 %108, label %109, label %133, !dbg !46961

109:                                              ; preds = %102
  fence acquire, !dbg !46961
  %110 = call { ptr } @"std::memory::alloc::ThinAllocation::__init__()"(ptr %105), !dbg !46961
  %111 = load i64, ptr %98, align 8, !dbg !46961
  %112 = and i64 %111, -9223372036854775808, !dbg !46961
  %113 = icmp ne i64 %112, 0, !dbg !46961
  br i1 %113, label %114, label %115, !dbg !46961

114:                                              ; preds = %109
  br label %128, !dbg !46961

115:                                              ; preds = %109
  %116 = load i64, ptr %98, align 8, !dbg !46961
  %117 = and i64 %116, 4611686018427387904, !dbg !46961
  %118 = icmp ne i64 %117, 0, !dbg !46961
  %119 = xor i1 %118, true, !dbg !46961
  br i1 %119, label %120, label %123, !dbg !46961

120:                                              ; preds = %115
  %121 = getelementptr { ptr, i64, i64 }, ptr %12, i32 0, i32 1, !dbg !46961
  %122 = load i64, ptr %121, align 8, !dbg !46961
  br label %126, !dbg !46961

123:                                              ; preds = %115
  %124 = load i64, ptr %98, align 8, !dbg !46961
  %125 = shl i64 %124, 3, !dbg !46961
  br label %126, !dbg !46961

126:                                              ; preds = %120, %123
  %127 = phi i64 [ %125, %123 ], [ %122, %120 ], !dbg !46961
  br label %128, !dbg !46961

128:                                              ; preds = %114, %126
  %129 = phi i64 [ %127, %126 ], [ 23, %114 ], !dbg !46961
  %130 = add i64 %129, 8, !dbg !46961
  call void asm sideeffect "nop", ""(), !dbg !46961
  %131 = insertvalue { i64 } undef, i64 %130, 0, !dbg !46985
  %132 = call { { ptr }, { i64 } } @"std::memory::alloc::ThinAllocation::unsafe_with_layout()"({ ptr } %110, { i64 } %131), !dbg !46961
  call void @"std::memory::alloc::dealloc()"({ { ptr }, { i64 } } %132), !dbg !46961
  br label %134, !dbg !46961

133:                                              ; preds = %102
  br label %134, !dbg !46961

134:                                              ; preds = %128, %133
  br label %136, !dbg !46961

135:                                              ; preds = %96
  br label %136, !dbg !46961

136:                                              ; preds = %134, %135
  call void @llvm.lifetime.end.p0(ptr %12), !dbg !46961
  br label %137, !dbg !46986

137:                                              ; preds = %94, %136
  %138 = phi i64 [ -1, %94 ], [ %97, %136 ], !dbg !46987
  ret i64 %138, !dbg !46986
}
!1 = distinct !DICompileUnit(language: DW_LANG_Mojo, file: !713, producer: "Mojo", isOptimized: false, runtimeVersion: 0, emissionKind: LineTablesOnly, nameTableKind: None)
!49 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !717, file: !717, line: 539, type: !716, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !814)
!54 = distinct !DISubprogram(name: "unsafe_bitcast", linkageName: "std::memory::pointer::Pointer::unsafe_bitcast()", scope: !717, file: !717, line: 2184, type: !716, scopeLine: 2184, spFlags: DISPFlagDefinition, unit: !1, annotations: !824)
!55 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::pointer::Pointer::__init__()", scope: !717, file: !717, line: 539, type: !716, scopeLine: 539, spFlags: DISPFlagDefinition, unit: !1, annotations: !826)
!56 = distinct !DISubprogram(name: "fetch_sub", linkageName: "std::atomic::atomic::Atomic::fetch_sub()", scope: !827, file: !827, line: 497, type: !716, scopeLine: 497, spFlags: DISPFlagDefinition, unit: !1, annotations: !829)
!57 = distinct !DISubprogram(name: "__init__", linkageName: "std::memory::alloc::Layout::__init__()", scope: !830, file: !830, line: 1071, type: !716, scopeLine: 1071, spFlags: DISPFlagDefinition, unit: !1, annotations: !832)
!713 = !DIFile(filename: "<unknown>", directory: "")
!715 = !{null}
!716 = !DISubroutineType(cc: DW_CC_normal, types: !715)
!717 = !DIFile(filename: "Mojo/stdlib/std/memory/pointer.mojo", directory: "")
!813 = !{!"mojo_source_name", !"(shortened)"}
!814 = !{!813}
!823 = !{!"mojo_source_name", !"(shortened)"}
!824 = !{!823}
!825 = !{!"mojo_source_name", !"(shortened)"}
!826 = !{!825}
!827 = !DIFile(filename: "Mojo/stdlib/std/atomic/atomic.mojo", directory: "")
!828 = !{!"mojo_source_name", !"(shortened)"}
!829 = !{!828}
!830 = !DIFile(filename: "Mojo/stdlib/std/memory/alloc.mojo", directory: "")
!831 = !{!"mojo_source_name", !"(shortened)"}
!832 = !{!831}
!1926 = !DIFile(filename: "buck-out/v2/art/cell/src/pkg/__pkg__/0123456789abcdef/src/pkg/r.mojo", directory: "")
!46733 = distinct !DISubprogram(name: "kind_of", linkageName: "pkg::r::kind_of()", scope: !1926, file: !1926, line: 64, type: !716, scopeLine: 64, spFlags: DISPFlagDefinition, unit: !1, annotations: !46735)
!46734 = !{!"mojo_source_name", !"(shortened)"}
!46735 = !{!46734}
!46736 = !DILocation(line: 67, column: 5, scope: !46733)
!46737 = !DILocation(line: 2205, column: 16, scope: !54, inlinedAt: !46736)
!46738 = !DILocation(line: 71, column: 17, scope: !46733)
!46739 = !DILocation(line: 2205, column: 16, scope: !54, inlinedAt: !46738)
!46740 = !DILocation(line: 0, scope: !46733)
!46741 = !DILocation(line: 65, column: 9, scope: !46733)
!46742 = !DILocation(line: 65, column: 21, scope: !46733)
!46743 = !DILocation(line: 67, column: 9, scope: !46733)
!46744 = !DILocation(line: 67, column: 22, scope: !46733)
!46745 = !DILocation(line: 67, column: 15, scope: !46733)
!46746 = !DILocation(line: 539, column: 9, scope: !49, inlinedAt: !46736)
!46747 = !DILocation(line: 547, column: 10, scope: !49, inlinedAt: !46736)
!46748 = !DILocation(line: 2210, column: 37, scope: !54, inlinedAt: !46736)
!46749 = !DILocation(line: 539, column: 9, scope: !55, inlinedAt: !46737)
!46750 = !DILocation(line: 547, column: 10, scope: !55, inlinedAt: !46737)
!46751 = !DILocation(line: 525, column: 41, scope: !56, inlinedAt: !46736)
!46752 = !DILocation(line: 525, column: 33, scope: !56, inlinedAt: !46736)
!46753 = !DILocation(line: 531, column: 39, scope: !56, inlinedAt: !46736)
!46754 = !DILocation(line: 531, column: 10, scope: !56, inlinedAt: !46736)
!46755 = !DILocation(line: 1071, column: 9, scope: !57, inlinedAt: !46736)
!46756 = !DILocation(line: 69, column: 24, scope: !46733)
!46757 = !DILocation(line: 69, column: 17, scope: !46733)
!46758 = !DILocation(line: 69, column: 5, scope: !46733)
!46759 = !DILocation(line: 71, column: 24, scope: !46733)
!46760 = !DILocation(line: 539, column: 9, scope: !49, inlinedAt: !46738)
!46761 = !DILocation(line: 547, column: 10, scope: !49, inlinedAt: !46738)
!46762 = !DILocation(line: 2210, column: 37, scope: !54, inlinedAt: !46738)
!46763 = !DILocation(line: 539, column: 9, scope: !55, inlinedAt: !46739)
!46764 = !DILocation(line: 547, column: 10, scope: !55, inlinedAt: !46739)
!46765 = !DILocation(line: 525, column: 41, scope: !56, inlinedAt: !46738)
!46766 = !DILocation(line: 525, column: 33, scope: !56, inlinedAt: !46738)
!46767 = !DILocation(line: 531, column: 39, scope: !56, inlinedAt: !46738)
!46768 = !DILocation(line: 531, column: 10, scope: !56, inlinedAt: !46738)
!46769 = !DILocation(line: 1071, column: 9, scope: !57, inlinedAt: !46738)
!46770 = !DILocation(line: 71, column: 5, scope: !46733)
!46771 = !DILocation(line: 75, column: 5, scope: !46733)
!46778 = distinct !DISubprogram(name: "field_write", linkageName: "pkg::r::field_write()", scope: !1926, file: !1926, line: 78, type: !716, scopeLine: 78, spFlags: DISPFlagDefinition, unit: !1, annotations: !46780)
!46779 = !{!"mojo_source_name", !"(shortened)"}
!46780 = !{!46779}
!46781 = !DILocation(line: 80, column: 19, scope: !46778)
!46782 = !DILocation(line: 2205, column: 16, scope: !54, inlinedAt: !46781)
!46783 = !DILocation(line: 0, scope: !46778)
!46784 = !DILocation(line: 79, column: 9, scope: !46778)
!46785 = !DILocation(line: 79, column: 21, scope: !46778)
!46786 = !DILocation(line: 80, column: 9, scope: !46778)
!46787 = !DILocation(line: 539, column: 9, scope: !49, inlinedAt: !46781)
!46788 = !DILocation(line: 547, column: 10, scope: !49, inlinedAt: !46781)
!46789 = !DILocation(line: 2210, column: 37, scope: !54, inlinedAt: !46781)
!46790 = !DILocation(line: 539, column: 9, scope: !55, inlinedAt: !46782)
!46791 = !DILocation(line: 547, column: 10, scope: !55, inlinedAt: !46782)
!46792 = !DILocation(line: 525, column: 41, scope: !56, inlinedAt: !46781)
!46793 = !DILocation(line: 525, column: 33, scope: !56, inlinedAt: !46781)
!46794 = !DILocation(line: 531, column: 39, scope: !56, inlinedAt: !46781)
!46795 = !DILocation(line: 531, column: 10, scope: !56, inlinedAt: !46781)
!46796 = !DILocation(line: 1071, column: 9, scope: !57, inlinedAt: !46781)
!46797 = !DILocation(line: 78, column: 5, scope: !46778)
!46954 = distinct !DISubprogram(name: "try_name", linkageName: "pkg::r::try_name()", scope: !1926, file: !1926, line: 90, type: !716, scopeLine: 90, spFlags: DISPFlagDefinition, unit: !1, annotations: !46958)
!46955 = distinct !DILexicalBlock(scope: !46954, file: !1926, line: 93, column: 9)
!46956 = distinct !DILexicalBlock(scope: !46954, file: !1926, line: 95, column: 9)
!46957 = !{!"mojo_source_name", !"(shortened)"}
!46958 = !{!46957}
!46959 = !DILocation(line: 93, column: 22, scope: !46955)
!46960 = !DILocation(line: 2205, column: 16, scope: !54, inlinedAt: !46959)
!46961 = !DILocation(line: 93, column: 54, scope: !46955)
!46962 = !DILocation(line: 2205, column: 16, scope: !54, inlinedAt: !46961)
!46963 = !DILocation(line: 0, scope: !46954)
!46964 = !DILocation(line: 93, column: 31, scope: !46955)
!46965 = !DILocation(line: 539, column: 9, scope: !49, inlinedAt: !46959)
!46966 = !DILocation(line: 547, column: 10, scope: !49, inlinedAt: !46959)
!46967 = !DILocation(line: 2210, column: 37, scope: !54, inlinedAt: !46959)
!46968 = !DILocation(line: 539, column: 9, scope: !55, inlinedAt: !46960)
!46969 = !DILocation(line: 547, column: 10, scope: !55, inlinedAt: !46960)
!46970 = !DILocation(line: 525, column: 41, scope: !56, inlinedAt: !46959)
!46971 = !DILocation(line: 525, column: 33, scope: !56, inlinedAt: !46959)
!46972 = !DILocation(line: 531, column: 39, scope: !56, inlinedAt: !46959)
!46973 = !DILocation(line: 531, column: 10, scope: !56, inlinedAt: !46959)
!46974 = !DILocation(line: 1071, column: 9, scope: !57, inlinedAt: !46959)
!46975 = !DILocation(line: 96, column: 5, scope: !46956)
!46976 = !DILocation(line: 539, column: 9, scope: !49, inlinedAt: !46961)
!46977 = !DILocation(line: 547, column: 10, scope: !49, inlinedAt: !46961)
!46978 = !DILocation(line: 2210, column: 37, scope: !54, inlinedAt: !46961)
!46979 = !DILocation(line: 539, column: 9, scope: !55, inlinedAt: !46962)
!46980 = !DILocation(line: 547, column: 10, scope: !55, inlinedAt: !46962)
!46981 = !DILocation(line: 525, column: 41, scope: !56, inlinedAt: !46961)
!46982 = !DILocation(line: 525, column: 33, scope: !56, inlinedAt: !46961)
!46983 = !DILocation(line: 531, column: 39, scope: !56, inlinedAt: !46961)
!46984 = !DILocation(line: 531, column: 10, scope: !56, inlinedAt: !46961)
!46985 = !DILocation(line: 1071, column: 9, scope: !57, inlinedAt: !46961)
!46986 = !DILocation(line: 96, column: 5, scope: !46954)
!46987 = !DILocation(line: 92, column: 5, scope: !46954)
!54489 = !{!"function_entry_count", i64 1}
!54490 = !{!"branch_weights", i32 0, i32 1}
!54491 = !{!"branch_weights", i32 1, i32 1}
!54492 = !{!"function_entry_count", i64 2}
!54493 = !{!"branch_weights", i32 1, i32 0}
!54497 = !{!"function_entry_count", i64 4}
!54569 = !{!"branch_weights", i32 1, i32 2}
!54574 = !{!"branch_weights", i32 1, i32 3}
