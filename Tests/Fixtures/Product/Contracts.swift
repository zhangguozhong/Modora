import ModoraRouter

public struct A { public init() {} }
open class B { public init() {} }
public struct Page: ModuleRoute {}

#if OWNER || UNBOUND
import ModoraModule
#if OWNER
@SubApp
#endif
public final class Shop: SubApplication {
    public init() {}
}
#endif
