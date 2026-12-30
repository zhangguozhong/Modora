import ModoraCore

public extension ServiceFactory {
    /// 用同一组构造参数生成注册边和运行期查找，避免手填两份容易漂移的依赖清单。
    /// 这里只登记函数，不执行工厂。已有闭包工厂仍可继续使用。
    static func typed<T, each D>(
        _ type: T.Type,
        scope: ServiceScope,
        constructor: @escaping (repeat each D) throws -> T
    ) -> Self {
        var dependencies: [Any.Type] = []
        repeat dependencies.append((each D).self)
        return Self(
            type: type,
            engine: ServiceEngine(dependencies: dependencies, scope: scope, contextual: true) {
                resolver in try constructor(repeat resolver.resolve((each D).self))
            }
        )
    }
}

public extension ModoraManager {
    /// 对当前目录中的已知构造参数做无副作用预检。不能据此推断未来创建的页面会读取哪些服务。
    /// 瞬时服务继承调用者的寿命边界，同一个瞬时工厂可能需要按不同来源分别校验。
    func validateServiceGraph() throws {
        try validateOrThrow()
        struct Visit: Hashable {
            let key: ObjectIdentifier
            let lifetime: ServiceScope?
        }
        let services = catalog.services
        var path = [Any.Type]()
        var active = Set<ObjectIdentifier>()
        var done = Set<Visit>()
        func visit(_ type: Any.Type, from parent: ServiceScope?) throws {
            let key = ObjectIdentifier(type)
            let caller = path.last ?? type
            if services.conflicts.contains(key) { throw ModoraError.duplicateService(type) }
            guard let entry = services.entries[key] else {
                throw ModoraError.missingService(module: caller, service: type)
            }
            guard case .factory(let descriptor) = entry else {
                if parent?.allowsModule == false {
                    throw ModoraError.lifetimeMismatch(module: caller, service: type)
                }
                return
            }
            let definition = try descriptor.factory.definition()
            if let parent,
                !parent.permits(definition.scope)
                    || (!parent.allowsModule && descriptor.module != nil)
            {
                throw ModoraError.lifetimeMismatch(module: caller, service: type)
            }
            guard let edges = definition.dependencies else { return }
            let lifetime = definition.scope == .transient ? parent : definition.scope
            let visitKey = Visit(key: key, lifetime: lifetime)
            guard !done.contains(visitKey) else { return }
            guard active.insert(key).inserted else {
                throw ModoraError.circularDependency(path + [type])
            }
            path.append(type)
            defer {
                path.removeLast()
                active.remove(key)
            }
            for child in edges { try visit(child, from: lifetime) }
            done.insert(visitKey)
        }
        for entry in services.entries.values {
            if case .factory(let descriptor) = entry {
                try visit(descriptor.factory.type, from: nil)
            }
        }
    }
}
